import Foundation
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Errors thrown by `BoundedSubprocess` and `AdapterStreamProcess`.
public enum SubprocessError: Error, Equatable, Sendable {
  case trackerStopped
  case launchFailed(String)
  case outputLimitExceeded(String)
  case timedOut
}

/// Thread-safe handle that guarantees synchronous `SIGKILL` delivery without PID reuse hazards.
///
/// Child processes spawned from Swift concurrency threads can inherit a signal mask that blocks
/// `SIGTERM`, so teardown uses `SIGKILL` against the child process group when the child leads one.
/// `SIGKILL` is issued while holding the state lock so `markExited()` cannot complete before an
/// in-flight kill returns, eliminating PID-reuse races with `waitpid`.
public final class ProcessKillHandle: Sendable {
  private struct Target: Sendable {
    let pid: pid_t
    let isGroupLeader: Bool
  }

  private enum State: Sendable {
    case pending
    case running(Target)
    case killed
    case exited
  }

  private let state = Mutex(State.pending)

  public init() {}

  /// Records a launched child process. If `killSynchronously()` already fired before launch
  /// finished, the child is killed immediately.
  public func didLaunch(pid: pid_t, isGroupLeader: Bool? = nil) {
    guard pid > 0 else { return }
    let target = Target(pid: pid, isGroupLeader: isGroupLeader ?? (getpgid(pid) == pid))
    state.withLock { current in
      switch current {
      case .pending:
        current = .running(target)
      case .killed:
        Self.sendSIGKILL(to: target)
      case .running, .exited:
        break
      }
    }
  }

  /// Sends `SIGKILL` synchronously before returning. Safe to call repeatedly.
  public func killSynchronously() {
    state.withLock { current in
      switch current {
      case .pending:
        current = .killed
      case .running(let target):
        current = .killed
        Self.sendSIGKILL(to: target)
      case .killed, .exited:
        break
      }
    }
  }

  /// Marks the process as exited so future calls never signal a reused PID.
  public func markExited() {
    state.withLock { current in
      if case .running = current {
        current = .exited
      } else if case .pending = current {
        current = .exited
      }
    }
  }

  private static func sendSIGKILL(to target: Target) {
    if target.isGroupLeader {
      ProcessGroupSpawn.signalGroup(target.pid, signal: SIGKILL)
    } else {
      _ = kill(target.pid, SIGKILL)
    }
  }
}

/// Tracks every active subprocess owned by a provider so `stop()` kills all of them synchronously.
public final class SubprocessTracker: Sendable {
  private struct State: Sendable {
    var isStopped = false
    var handles: [UUID: ProcessKillHandle] = [:]
  }

  private let state = Mutex(State())

  public init() {}

  /// Allows registering new processes after a previous `killAllSynchronously()` on restart.
  public func begin() {
    state.withLock { $0.isStopped = false }
  }

  /// Registers a new handle unless the tracker is already stopped.
  public func register() -> (id: UUID, handle: ProcessKillHandle)? {
    let id = UUID()
    let handle = ProcessKillHandle()
    let accepted = state.withLock { current -> Bool in
      guard !current.isStopped else { return false }
      current.handles[id] = handle
      return true
    }
    return accepted ? (id, handle) : nil
  }

  public func unregister(_ id: UUID) {
    _ = state.withLock { $0.handles.removeValue(forKey: id) }
  }

  /// Marks the tracker stopped and sends `SIGKILL` to every registered process before returning.
  public func killAllSynchronously() {
    let handles = state.withLock { current -> [ProcessKillHandle] in
      current.isStopped = true
      let live = Array(current.handles.values)
      current.handles.removeAll()
      return live
    }
    for handle in handles {
      handle.killSynchronously()
    }
  }
}

/// Shared clean environment builder that strips `DYLD_*`, `PERL5*`, and other injection variables.
public enum CleanProcessEnvironment {
  public static func make(
    from source: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    var env: [String: String] = [
      "PATH": "/usr/bin:/bin",
      "LC_ALL": "C",
    ]
    for key in ["HOME", "TMPDIR"] {
      if let value = source[key], !value.isEmpty,
        !value.utf8.contains(where: { $0 == 0 || $0 == 0x0A || $0 == 0x0D })
      {
        env[key] = value
      }
    }
    return env
  }
}

/// Reads stdout and stderr descriptors on a dedicated thread using `poll()` and a wake pipe.
final class BoundedPipeDrain: Sendable {
  enum Source: Sendable {
    case output
    case error
  }

  enum Event: Sendable {
    case data(Data, Source)
    case endOfFile(Source)
  }

  private let wakeWriteFD: Mutex<Int32>

  /// Takes ownership of `outputFD` and `errorFD` and closes them when finished or on error.
  init?(
    outputFD: Int32,
    errorFD: Int32,
    onEvent: @escaping @Sendable (Event) -> Void
  ) {
    guard let wakePipe = try? ProcessGroupSpawn.makePipe(closeOnExec: true) else {
      ProcessGroupSpawn.closeFD(outputFD)
      ProcessGroupSpawn.closeFD(errorFD)
      return nil
    }
    ProcessGroupSpawn.setNoSigPipe(wakePipe.writeFD)
    wakeWriteFD = Mutex(wakePipe.writeFD)

    let thread = Thread {
      Self.drain(
        sources: [(outputFD, .output), (errorFD, .error)],
        wakeReadFD: wakePipe.readFD,
        onEvent: onEvent
      )
    }
    thread.name = "dev.notchrig.process-spawn.pipe-drain"
    thread.start()
  }

  /// Interrupts `poll()` and closes the wake write descriptor synchronously.
  func stop() {
    let fd = wakeWriteFD.withLock { current -> Int32 in
      let old = current
      current = -1
      return old
    }
    guard fd >= 0 else { return }
    var byte: UInt8 = 0
    _ = write(fd, &byte, 1)
    ProcessGroupSpawn.closeFD(fd)
  }

  deinit {
    stop()
  }

  private static func drain(
    sources: [(fd: Int32, source: Source)],
    wakeReadFD: Int32,
    onEvent: @Sendable (Event) -> Void
  ) {
    var openSources = sources
    defer {
      for item in openSources {
        ProcessGroupSpawn.closeFD(item.fd)
      }
      ProcessGroupSpawn.closeFD(wakeReadFD)
    }

    var buffer = [UInt8](repeating: 0, count: 32 * 1024)
    while !openSources.isEmpty {
      var descriptors = openSources.map {
        pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0)
      }
      descriptors.append(pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0))

      let ready = poll(&descriptors, nfds_t(descriptors.count), -1)
      if ready < 0 {
        if errno == EINTR { continue }
        break
      }
      if let wakeEvents = descriptors.last?.revents, wakeEvents != 0 {
        return
      }

      var closedIndices: [Int] = []
      for index in openSources.indices where descriptors[index].revents != 0 {
        let entry = openSources[index]
        let count = readChunk(entry.fd, into: &buffer)
        if count > 0 {
          onEvent(.data(Data(buffer[..<count]), entry.source))
        } else {
          closedIndices.append(index)
          onEvent(.endOfFile(entry.source))
        }
      }

      for index in closedIndices.reversed() {
        let entry = openSources.remove(at: index)
        ProcessGroupSpawn.closeFD(entry.fd)
      }
    }
  }

  private static func readChunk(_ fd: Int32, into buffer: inout [UInt8]) -> Int {
    while true {
      let count = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return 0 }
        #if canImport(Darwin)
          return Darwin.read(fd, base, raw.count)
        #elseif canImport(Glibc)
          return Glibc.read(fd, base, raw.count)
        #else
          return Musl.read(fd, base, raw.count)
        #endif
      }
      if count < 0, errno == EINTR { continue }
      return count
    }
  }
}

/// Collects stdout/stderr bytes up to a hard cap and triggers termination when runaway limits hit.
struct BoundedByteAccumulator: Sendable {
  let maxBytes: Int
  let runawayBytes: Int
  private(set) var totalBytes = 0
  private(set) var data = Data()
  private(set) var didExceedMax = false
  private(set) var didExceedRunaway = false

  init(maxBytes: Int, runawayMultiplier: Int = 4) {
    self.maxBytes = max(1, maxBytes)
    self.runawayBytes = max(
      self.maxBytes, self.maxBytes.multipliedReportingOverflow(by: runawayMultiplier).partialValue)
  }

  mutating func append(_ chunk: Data) -> Bool {
    guard !chunk.isEmpty else { return false }
    totalBytes += chunk.count
    if totalBytes > runawayBytes {
      didExceedRunaway = true
      didExceedMax = true
      return true
    }
    if data.count >= maxBytes {
      didExceedMax = true
      return false
    }
    let remaining = maxBytes - data.count
    if chunk.count <= remaining {
      data.append(chunk)
    } else {
      data.append(chunk.prefix(remaining))
      didExceedMax = true
    }
    return false
  }
}

private enum SpawnBridge {
  static func makePipe() throws -> PipePair {
    let raw: PipePair
    do {
      raw = try ProcessGroupSpawn.makePipe(closeOnExec: true)
    } catch {
      throw SubprocessError.launchFailed(describe(error))
    }
    return PipePair(
      readFD: ProcessGroupSpawn.moveAboveStdStreams(raw.readFD),
      writeFD: ProcessGroupSpawn.moveAboveStdStreams(raw.writeFD)
    )
  }

  static func spawn(
    executable: URL,
    arguments: [String],
    environment: [String: String],
    outputPipe: PipePair,
    errorPipe: PipePair
  ) throws -> pid_t {
    let envStrings = environment.map { "\($0.key)=\($0.value)" }
    do {
      return try ProcessGroupSpawn.spawn(
        executablePath: executable.path(percentEncoded: false),
        arguments: arguments,
        environment: envStrings,
        stdoutFD: outputPipe.writeFD,
        stderrFD: errorPipe.writeFD,
        stdinDevNull: true,
        closeFDs: [outputPipe.readFD, errorPipe.readFD],
        resetSignals: .all
      )
    } catch {
      throw SubprocessError.launchFailed(describe(error))
    }
  }

  static func startExitWaiter(
    pid: pid_t,
    handle: ProcessKillHandle,
    name: String,
    onExit: @escaping @Sendable (Int32) -> Void
  ) {
    let thread = Thread {
      let peek = ProcessGroupSpawn.waitForExitWithoutReaping(pid: pid)
      // Mark exited while the zombie still reserves `pid` so no concurrent `killSynchronously()`
      // can signal a reused PID after `reap`.
      handle.markExited()
      if peek != .childUnavailable {
        ProcessGroupSpawn.signalGroup(pid, signal: SIGKILL)
      }
      let result = ProcessGroupSpawn.reap(pid: pid)
      let status =
        (peek == .exited && result.reaped == pid)
        ? ProcessGroupSpawn.decodeExitCode(result.status)
        : -1
      onExit(status)
    }
    thread.name = name
    thread.start()
  }

  private static func describe(_ error: any Error) -> String {
    guard let spawnError = error as? ProcessSpawnError else {
      return error.localizedDescription
    }
    switch spawnError {
    case .pipeFailed(let code):
      return "pipe failed: \(String(cString: strerror(code)))"
    case .chdirFailed(let code):
      return "chdir failed: \(String(cString: strerror(code)))"
    case .spawnFailed(let code):
      return "posix_spawn failed: \(String(cString: strerror(code)))"
    }
  }
}

/// Runs one short-lived executable directly via `posix_spawn` (never via a shell) with
/// process-group isolation, bounded output buffers, and synchronous `SIGKILL` cancellation.
@MainActor
public final class BoundedSubprocess {
  public struct Result: Sendable {
    public let status: Int32
    public let output: String
    public let errorOutput: String

    public init(status: Int32, output: String, errorOutput: String) {
      self.status = status
      self.output = output
      self.errorOutput = errorOutput
    }
  }

  public static let defaultMaxOutputBytes = 4 * 1024 * 1024
  public static let defaultMaxErrorBytes = 64 * 1024

  private final class Collector: Sendable {
    struct State: Sendable {
      var stdout: BoundedByteAccumulator
      var stderr: BoundedByteAccumulator
      var openSources: Set<BoundedPipeDrain.Source> = [.output, .error]
      var exitStatus: Int32?
      var didTimeOut = false
    }

    let state: Mutex<State>
    let handle: ProcessKillHandle

    init(maxOutputBytes: Int, maxErrorBytes: Int, handle: ProcessKillHandle) {
      self.state = Mutex(
        State(
          stdout: BoundedByteAccumulator(maxBytes: maxOutputBytes),
          stderr: BoundedByteAccumulator(maxBytes: maxErrorBytes)
        ))
      self.handle = handle
    }

    func append(_ data: Data, source: BoundedPipeDrain.Source) {
      let shouldKill = state.withLock { current -> Bool in
        switch source {
        case .output: current.stdout.append(data)
        case .error: current.stderr.append(data)
        }
      }
      if shouldKill {
        handle.killSynchronously()
      }
    }

    func finish(_ source: BoundedPipeDrain.Source) -> Bool {
      state.withLock { current in
        current.openSources.remove(source)
        return current.exitStatus != nil && current.openSources.isEmpty
      }
    }

    func markExited(status: Int32) -> Bool {
      state.withLock { current in
        current.exitStatus = status
        return current.openSources.isEmpty
      }
    }

    func markTimedOut() {
      state.withLock { $0.didTimeOut = true }
    }

    var didTimeOut: Bool { state.withLock { $0.didTimeOut } }

    func snapshot() -> (
      status: Int32?, stdout: BoundedByteAccumulator, stderr: BoundedByteAccumulator
    ) {
      state.withLock { ($0.exitStatus, $0.stdout, $0.stderr) }
    }
  }

  /// Launches `executable` directly with `arguments` and a stripped environment.
  public static func run(
    executable: URL,
    arguments: [String],
    tracker: SubprocessTracker? = nil,
    maxOutputBytes: Int = defaultMaxOutputBytes,
    maxErrorBytes: Int = defaultMaxErrorBytes,
    environment: [String: String] = CleanProcessEnvironment.make(),
    timeout: TimeInterval? = nil
  ) async throws -> Result {
    try Task.checkCancellation()
    let registered: (id: UUID, handle: ProcessKillHandle)?
    if let tracker {
      guard let entry = tracker.register() else {
        throw SubprocessError.trackerStopped
      }
      registered = entry
    } else {
      registered = nil
    }
    let handle = registered?.handle ?? ProcessKillHandle()
    defer {
      if let tracker, let id = registered?.id {
        tracker.unregister(id)
      }
    }

    let outputPipe = try SpawnBridge.makePipe()
    let errorPipe: PipePair
    do {
      errorPipe = try SpawnBridge.makePipe()
    } catch {
      outputPipe.closeBoth()
      throw error
    }

    let collector = Collector(
      maxOutputBytes: maxOutputBytes,
      maxErrorBytes: maxErrorBytes,
      handle: handle
    )
    let (doneStream, doneContinuation) = AsyncStream<Void>.makeStream()

    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      let pid: pid_t
      do {
        pid = try SpawnBridge.spawn(
          executable: executable,
          arguments: arguments,
          environment: environment,
          outputPipe: outputPipe,
          errorPipe: errorPipe
        )
      } catch {
        outputPipe.closeBoth()
        errorPipe.closeBoth()
        handle.markExited()
        doneContinuation.finish()
        throw error
      }
      outputPipe.closeWrite()
      errorPipe.closeWrite()
      handle.didLaunch(pid: pid, isGroupLeader: true)

      SpawnBridge.startExitWaiter(
        pid: pid,
        handle: handle,
        name: "dev.notchrig.process-spawn.waiter"
      ) { status in
        if collector.markExited(status: status) {
          doneContinuation.yield(())
          doneContinuation.finish()
        }
      }

      guard
        let drain = BoundedPipeDrain(
          outputFD: outputPipe.readFD,
          errorFD: errorPipe.readFD,
          onEvent: { event in
            switch event {
            case .data(let data, let source):
              collector.append(data, source: source)
            case .endOfFile(let source):
              if collector.finish(source) {
                doneContinuation.yield(())
                doneContinuation.finish()
              }
            }
          })
      else {
        handle.killSynchronously()
        doneContinuation.finish()
        throw SubprocessError.launchFailed("Could not start subprocess pipe drain.")
      }

      // A hung child would otherwise block its caller (and every action queued behind it) forever.
      let watchdog = timeout.map { limit in
        Task {
          try? await Task.sleep(for: .seconds(limit))
          guard !Task.isCancelled, collector.snapshot().status == nil else { return }
          collector.markTimedOut()
          handle.killSynchronously()
          doneContinuation.yield(())
          doneContinuation.finish()
        }
      }
      for await _ in doneStream {
        break
      }
      watchdog?.cancel()
      drain.stop()
      try Task.checkCancellation()
      if collector.didTimeOut {
        throw SubprocessError.timedOut
      }

      let snapshot = collector.snapshot()
      if snapshot.stdout.didExceedMax {
        throw SubprocessError.outputLimitExceeded(
          "Subprocess stdout exceeded \(maxOutputBytes) bytes.")
      }
      guard let status = snapshot.status else {
        throw CancellationError()
      }
      return Result(
        status: status,
        output: String(decoding: snapshot.stdout.data, as: UTF8.self),
        errorOutput: String(decoding: snapshot.stderr.data, as: UTF8.self)
      )
    } onCancel: {
      handle.killSynchronously()
      doneContinuation.finish()
    }
  }
}

/// Long-lived NDJSON streaming subprocess built on `ProcessGroupSpawn` with bounded line and
/// stderr buffers and synchronous `SIGKILL` shutdown.
@MainActor
public final class AdapterStreamProcess {
  private final class StopFlag: Sendable {
    private let stopped = Mutex(false)

    var isStopped: Bool { stopped.withLock { $0 } }

    func markStopped() -> Bool {
      stopped.withLock { current in
        if current { return false }
        current = true
        return true
      }
    }
  }

  private let tracker: SubprocessTracker
  private let trackerID: UUID
  private let handle: ProcessKillHandle
  private let stopFlag = StopFlag()
  private var drain: BoundedPipeDrain?

  private init(
    tracker: SubprocessTracker,
    trackerID: UUID,
    handle: ProcessKillHandle
  ) {
    self.tracker = tracker
    self.trackerID = trackerID
    self.handle = handle
  }

  /// Launches a streaming child process. Neither `onLine` nor `onExit` fires after
  /// `stopSynchronously()` returns.
  public static func start(
    executable: URL,
    arguments: [String],
    tracker: SubprocessTracker,
    environment: [String: String] = CleanProcessEnvironment.make(),
    maxLineBytes: Int = BoundedLineSplitter.defaultMaximumLineBytes,
    maxErrorBytes: Int = BoundedSubprocess.defaultMaxErrorBytes,
    onLine: @escaping @Sendable (String) -> Void,
    onExit: @escaping @Sendable (Int32, String) -> Void
  ) throws -> AdapterStreamProcess {
    guard let registered = tracker.register() else {
      throw SubprocessError.trackerStopped
    }
    let outputPipe: PipePair
    let errorPipe: PipePair
    do {
      outputPipe = try SpawnBridge.makePipe()
      do {
        errorPipe = try SpawnBridge.makePipe()
      } catch {
        outputPipe.closeBoth()
        throw error
      }
    } catch {
      registered.handle.markExited()
      tracker.unregister(registered.id)
      throw error
    }

    let instance = AdapterStreamProcess(
      tracker: tracker,
      trackerID: registered.id,
      handle: registered.handle
    )

    final class StreamState: Sendable {
      struct Values: Sendable {
        var splitter: BoundedLineSplitter
        var stderr: BoundedByteAccumulator
        var exitStatus: Int32?
        var openSources: Set<BoundedPipeDrain.Source> = [.output, .error]
        var didNotifyExit = false
      }

      let values: Mutex<Values>
      let handle: ProcessKillHandle
      let stopFlag: StopFlag
      let tracker: SubprocessTracker
      let trackerID: UUID
      let onLine: @Sendable (String) -> Void
      let onExit: @Sendable (Int32, String) -> Void

      init(
        maxLineBytes: Int,
        maxErrorBytes: Int,
        handle: ProcessKillHandle,
        stopFlag: StopFlag,
        tracker: SubprocessTracker,
        trackerID: UUID,
        onLine: @escaping @Sendable (String) -> Void,
        onExit: @escaping @Sendable (Int32, String) -> Void
      ) {
        self.values = Mutex(
          Values(
            splitter: BoundedLineSplitter(limit: maxLineBytes),
            stderr: BoundedByteAccumulator(maxBytes: maxErrorBytes)
          ))
        self.handle = handle
        self.stopFlag = stopFlag
        self.tracker = tracker
        self.trackerID = trackerID
        self.onLine = onLine
        self.onExit = onExit
      }

      func emitIfNotStopped(_ line: String) {
        guard !stopFlag.isStopped else { return }
        onLine(line)
      }

      func handlePipeData(_ data: Data, source: BoundedPipeDrain.Source) {
        guard !stopFlag.isStopped else { return }
        switch source {
        case .output:
          let lines = values.withLock { $0.splitter.append(data) }
          for line in lines {
            emitIfNotStopped(line)
          }
        case .error:
          let shouldKill = values.withLock { $0.stderr.append(data) }
          if shouldKill {
            handle.killSynchronously()
          }
        }
      }

      func handleEOF(_ source: BoundedPipeDrain.Source) {
        let completion = values.withLock { current -> (String?, Int32, String)? in
          current.openSources.remove(source)
          guard let status = current.exitStatus, current.openSources.isEmpty, !current.didNotifyExit
          else {
            return nil
          }
          current.didNotifyExit = true
          return (
            current.splitter.finish(),
            status,
            String(decoding: current.stderr.data, as: UTF8.self)
          )
        }
        finish(completion)
      }

      func handleExit(status: Int32) {
        tracker.unregister(trackerID)
        let completion = values.withLock { current -> (String?, Int32, String)? in
          current.exitStatus = status
          guard current.openSources.isEmpty, !current.didNotifyExit else { return nil }
          current.didNotifyExit = true
          return (
            current.splitter.finish(),
            status,
            String(decoding: current.stderr.data, as: UTF8.self)
          )
        }
        finish(completion)
      }

      private func finish(_ completion: (String?, Int32, String)?) {
        guard let completion, !stopFlag.isStopped else { return }
        if let trailing = completion.0 {
          emitIfNotStopped(trailing)
        }
        guard !stopFlag.isStopped else { return }
        onExit(completion.1, completion.2)
      }
    }

    let state = StreamState(
      maxLineBytes: maxLineBytes,
      maxErrorBytes: maxErrorBytes,
      handle: registered.handle,
      stopFlag: instance.stopFlag,
      tracker: tracker,
      trackerID: registered.id,
      onLine: onLine,
      onExit: onExit
    )

    let pid: pid_t
    do {
      pid = try SpawnBridge.spawn(
        executable: executable,
        arguments: arguments,
        environment: environment,
        outputPipe: outputPipe,
        errorPipe: errorPipe
      )
    } catch {
      outputPipe.closeBoth()
      errorPipe.closeBoth()
      registered.handle.markExited()
      tracker.unregister(registered.id)
      throw error
    }
    outputPipe.closeWrite()
    errorPipe.closeWrite()
    registered.handle.didLaunch(pid: pid, isGroupLeader: true)

    SpawnBridge.startExitWaiter(
      pid: pid,
      handle: registered.handle,
      name: "dev.notchrig.process-spawn.stream-waiter"
    ) { status in
      state.handleExit(status: status)
    }

    guard
      let drain = BoundedPipeDrain(
        outputFD: outputPipe.readFD,
        errorFD: errorPipe.readFD,
        onEvent: { event in
          switch event {
          case .data(let data, let source):
            state.handlePipeData(data, source: source)
          case .endOfFile(let source):
            state.handleEOF(source)
          }
        })
    else {
      instance.stopSynchronously()
      throw SubprocessError.launchFailed("Could not start stream pipe drain.")
    }
    instance.drain = drain
    return instance
  }

  /// Synchronously blocks callbacks, sends `SIGKILL` to the child process group, and stops pipe
  /// draining before returning.
  public func stopSynchronously() {
    guard stopFlag.markStopped() else { return }
    handle.killSynchronously()
    drain?.stop()
    drain = nil
    tracker.unregister(trackerID)
  }

  isolated deinit {
    stopSynchronously()
  }
}
