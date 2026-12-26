import Foundation
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Errors thrown by `BoundedSubprocess`.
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
final class ProcessKillHandle: Sendable {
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

  /// Records a launched child process. If `killSynchronously()` already fired before launch
  /// finished, the child is killed immediately.
  func didLaunch(pid: pid_t) {
    guard pid > 0 else { return }
    let target = Target(pid: pid, isGroupLeader: getpgid(pid) == pid)
    let killNow = state.withLock { current -> Bool in
      switch current {
      case .pending:
        current = .running(target)
        return false
      case .killed:
        return true
      case .running, .exited:
        return false
      }
    }
    if killNow {
      Self.sendSIGKILL(to: target)
    }
  }

  /// Sends `SIGKILL` synchronously before returning. Safe to call repeatedly.
  func killSynchronously() {
    let target = state.withLock { current -> Target? in
      switch current {
      case .pending:
        current = .killed
        return nil
      case .running(let target):
        current = .killed
        return target
      case .killed, .exited:
        return nil
      }
    }
    if let target {
      Self.sendSIGKILL(to: target)
    }
  }

  /// Marks the process as exited so future calls never signal a reused PID.
  func markExited() {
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
      _ = kill(-target.pid, SIGKILL)
    } else {
      _ = kill(target.pid, SIGKILL)
    }
  }
}

/// Tracks every active subprocess owned by a provider so `stop()` kills all of them synchronously.
final class SubprocessTracker: Sendable {
  private struct State: Sendable {
    var isStopped = false
    var handles: [UUID: ProcessKillHandle] = [:]
  }

  private let state = Mutex(State())

  /// Allows registering new processes after a previous `killAllSynchronously()` on restart.
  func begin() {
    state.withLock { $0.isStopped = false }
  }

  /// Registers a new handle unless the tracker is already stopped.
  func register() -> (id: UUID, handle: ProcessKillHandle)? {
    let id = UUID()
    let handle = ProcessKillHandle()
    let accepted = state.withLock { current -> Bool in
      guard !current.isStopped else { return false }
      current.handles[id] = handle
      return true
    }
    return accepted ? (id, handle) : nil
  }

  func unregister(_ id: UUID) {
    _ = state.withLock { $0.handles.removeValue(forKey: id) }
  }

  /// Marks the tracker stopped and sends `SIGKILL` to every registered process before returning.
  func killAllSynchronously() {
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

/// Reads stdout and stderr on a dedicated thread using `poll()` and a wake pipe.
///
/// Raw duplicated descriptors are transferred to the thread so the implementation avoids
/// `readabilityHandler` / `DispatchIO` instability and stays strictly `Sendable`.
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
  private let isStopped = Mutex(false)

  /// Starts draining duplicated copies of `outputHandle` and `errorHandle`.
  ///
  /// The caller should close the original write ends after `Process.run()` succeeds.
  init?(
    outputHandle: FileHandle,
    errorHandle: FileHandle,
    onEvent: @escaping @Sendable (Event) -> Void
  ) {
    // Close-on-exec so a child spawned concurrently never inherits these descriptors.
    let outFD = fcntl(outputHandle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
    guard outFD >= 0 else { return nil }
    let errFD = fcntl(errorHandle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
    guard errFD >= 0 else {
      _ = close(outFD)
      return nil
    }
    var wakeFDs: [Int32] = [-1, -1]
    guard pipe(&wakeFDs) == 0 else {
      _ = close(outFD)
      _ = close(errFD)
      return nil
    }
    let wakeReadFD = wakeFDs[0]
    let wakeWrite = wakeFDs[1]
    _ = fcntl(wakeReadFD, F_SETFD, FD_CLOEXEC)
    _ = fcntl(wakeWrite, F_SETFD, FD_CLOEXEC)
    Self.disableBrokenPipeSignal(wakeWrite)
    wakeWriteFD = Mutex(wakeWrite)

    let thread = Thread {
      Self.drain(
        sources: [(outFD, .output), (errFD, .error)],
        wakeReadFD: wakeReadFD,
        onEvent: onEvent
      )
    }
    thread.name = "dev.notchhub.youtube-music.pipe-drain"
    thread.start()
  }

  /// Interrupts `poll()` and closes the wake write descriptor synchronously.
  func stop() {
    isStopped.withLock { $0 = true }
    let fd = wakeWriteFD.withLock { current -> Int32 in
      let old = current
      current = -1
      return old
    }
    guard fd >= 0 else { return }
    var byte: UInt8 = 0
    _ = write(fd, &byte, 1)
    _ = close(fd)
  }

  deinit {
    stop()
  }

  private static func disableBrokenPipeSignal(_ fd: Int32) {
    #if canImport(Darwin)
      _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    #endif
  }

  private static func drain(
    sources: [(fd: Int32, source: Source)],
    wakeReadFD: Int32,
    onEvent: @Sendable (Event) -> Void
  ) {
    var openSources = sources
    defer {
      for item in openSources {
        _ = close(item.fd)
      }
      _ = close(wakeReadFD)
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
      for index in openSources.indices {
        let revents = descriptors[index].revents
        guard revents != 0 else { continue }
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
        _ = close(entry.fd)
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

/// Runs one short-lived executable directly (never via a shell) with bounded output buffers and
/// synchronous `SIGKILL` cancellation.
@MainActor
public final class BoundedSubprocess {
  public struct Result: Sendable {
    public let status: Int32
    public let output: String
    public let errorOutput: String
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
  static func run(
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

    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = errorPipe

    let collector = Collector(
      maxOutputBytes: maxOutputBytes,
      maxErrorBytes: maxErrorBytes,
      handle: handle
    )
    let (doneStream, doneContinuation) = AsyncStream<Void>.makeStream()

    process.terminationHandler = { terminated in
      handle.markExited()
      if collector.markExited(status: terminated.terminationStatus) {
        doneContinuation.yield(())
        doneContinuation.finish()
      }
    }

    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      do {
        try process.run()
      } catch {
        handle.markExited()
        doneContinuation.finish()
        throw SubprocessError.launchFailed(error.localizedDescription)
      }
      handle.didLaunch(pid: process.processIdentifier)

      guard
        let drain = BoundedPipeDrain(
          outputHandle: outputPipe.fileHandleForReading,
          errorHandle: errorPipe.fileHandleForReading,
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
        throw SubprocessError.launchFailed("Could not duplicate subprocess pipes.")
      }
      try? outputPipe.fileHandleForWriting.close()
      try? errorPipe.fileHandleForWriting.close()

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
      withExtendedLifetime(process) {}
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

/// Long-lived NDJSON streaming subprocess with bounded line and stderr buffers and synchronous
/// `SIGKILL` shutdown.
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

  private let process = Process()
  private let tracker: SubprocessTracker
  private let trackerID: UUID
  private let handle: ProcessKillHandle
  private let stopFlag = StopFlag()
  private var drain: BoundedPipeDrain?

  private init(
    executable: URL,
    arguments: [String],
    environment: [String: String],
    tracker: SubprocessTracker,
    trackerID: UUID,
    handle: ProcessKillHandle
  ) {
    self.tracker = tracker
    self.trackerID = trackerID
    self.handle = handle
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
  }

  /// Launches a streaming child process. Neither `onLine` nor `onExit` fires after
  /// `stopSynchronously()` returns.
  static func start(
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
    let instance = AdapterStreamProcess(
      executable: executable,
      arguments: arguments,
      environment: environment,
      tracker: tracker,
      trackerID: registered.id,
      handle: registered.handle
    )
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    instance.process.standardOutput = outputPipe
    instance.process.standardError = errorPipe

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
        handle.markExited()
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
        guard let completion else { return }
        guard !stopFlag.isStopped else { return }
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

    instance.process.terminationHandler = { terminated in
      state.handleExit(status: terminated.terminationStatus)
    }

    do {
      try instance.process.run()
    } catch {
      registered.handle.markExited()
      tracker.unregister(registered.id)
      throw SubprocessError.launchFailed(error.localizedDescription)
    }
    registered.handle.didLaunch(pid: instance.process.processIdentifier)

    guard
      let drain = BoundedPipeDrain(
        outputHandle: outputPipe.fileHandleForReading,
        errorHandle: errorPipe.fileHandleForReading,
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
      throw SubprocessError.launchFailed("Could not duplicate stream pipes.")
    }
    try? outputPipe.fileHandleForWriting.close()
    try? errorPipe.fileHandleForWriting.close()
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
