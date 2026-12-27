#if os(macOS)
  import Darwin
  import Foundation
  import Synchronization

  /// Hardened out-of-process runner for external `.notchplugin` executables.
  ///
  /// - Re-verifies symlink containment (`realpath`), opens the executable with `O_NOFOLLOW`, checks
  ///   `fstat` (regular file + executable bit), and re-verifies SHA-256 directly from that open
  ///   descriptor immediately prior to `posix_spawn`.
  /// - Spawns executables directly via `posix_spawn` with zero shell involvement.
  /// - Isolates each plugin in its own process group (`POSIX_SPAWN_SETPGROUP`, `pgroup = 0`) and
  ///   prevents inheriting unrelated parent file descriptors (`POSIX_SPAWN_CLOEXEC_DEFAULT`).
  /// - Passes a minimal clean environment (`LC_ALL`, `PATH`, `HOME`, `TMPDIR` only).
  /// - Sets `F_SETNOSIGPIPE` and `O_NONBLOCK` on the host's stdin pipe so a crashed or stalled
  ///   child can never crash or block the main actor.
  /// - Delivers events through a single bounded FIFO `AsyncStream` with a per-second stdout rate
  ///   cap so a flooding plugin cannot reorder events or exhaust `@MainActor` tasks.
  /// - Reaps strictly in `waitid(WEXITED | WNOWAIT)` → unconditional `killpg` under lock →
  ///   `waitpid` order to eliminate PID-reuse races and prevent orphaned grandchildren from keeping
  ///   stdout/stderr open.
  @MainActor
  public final class ExternalPluginProcessRunner: ExternalPluginProcessHost {
    public static let maxQueuedEvents = 256
    public static let maxLinesPerSecond = 500

    public init() {}

    public func launch(
      plugin: DiscoveredExternalPlugin,
      pluginsDirectory: URL?,
      onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
    ) -> (any ExternalPluginProcess)? {
      let dispatcher = EventDispatcher.make(
        maxQueuedEvents: Self.maxQueuedEvents,
        maxLinesPerSecond: Self.maxLinesPerSecond,
        onEvent: onEvent
      )
      let handle = ManagedExternalProcess(
        executablePath: plugin.executableURL.path,
        bundleDirectory: plugin.bundleURL.path,
        pluginsDirectory: pluginsDirectory?.path,
        expectedSHA256: plugin.executableSHA256,
        dispatcher: dispatcher
      )
      handle.start()
      return handle
    }
  }

  /// Single ordered, bounded, rate-limited event bridge from background pipe threads to one
  /// `@MainActor` consumer `Task`.
  private final class EventDispatcher: Sendable {
    private struct RateState {
      var windowStartNanos: UInt64 = 0
      var linesInWindow = 0
      var failed = false
      var finished = false
      var pendingTerminal: ExternalPluginProcessEvent?
    }

    private let continuation: AsyncStream<ExternalPluginProcessEvent>.Continuation
    private let maxLinesPerSecond: Int
    private let state = Mutex(RateState())

    static func make(
      maxQueuedEvents: Int,
      maxLinesPerSecond: Int,
      onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
    ) -> EventDispatcher {
      let (stream, continuation) = AsyncStream<ExternalPluginProcessEvent>.makeStream(
        bufferingPolicy: .bufferingOldest(maxQueuedEvents)
      )
      let dispatcher = EventDispatcher(
        continuation: continuation,
        maxLinesPerSecond: maxLinesPerSecond
      )
      Task { @MainActor in
        for await event in stream {
          onEvent(event)
        }
        if let trailing = dispatcher.takePendingTerminal() {
          onEvent(trailing)
        }
      }
      return dispatcher
    }

    private init(
      continuation: AsyncStream<ExternalPluginProcessEvent>.Continuation,
      maxLinesPerSecond: Int
    ) {
      self.continuation = continuation
      self.maxLinesPerSecond = maxLinesPerSecond
    }

    private func takePendingTerminal() -> ExternalPluginProcessEvent? {
      state.withLock { inner in
        let event = inner.pendingTerminal
        inner.pendingTerminal = nil
        return event
      }
    }

    /// Enqueues a stdout frame line. Returns `false` if the plugin tripped the rate limit or the
    /// stream has already closed.
    func enqueueLine(_ line: Data) -> Bool {
      let now = DispatchTime.now().uptimeNanoseconds
      let oneSecond: UInt64 = 1_000_000_000
      let allowed: Bool = state.withLock { inner in
        guard !inner.failed, !inner.finished else { return false }
        if inner.windowStartNanos == 0 || now &- inner.windowStartNanos >= oneSecond {
          inner.windowStartNanos = now
          inner.linesInWindow = 1
          return true
        }
        inner.linesInWindow += 1
        if inner.linesInWindow > maxLinesPerSecond {
          inner.failed = true
          return false
        }
        return true
      }

      guard allowed else {
        emitTerminal(
          .protocolError("Stdout message rate limit exceeded (>\(maxLinesPerSecond)/s)."))
        return false
      }

      let result = continuation.yield(.line(line))
      if case .dropped = result {
        emitTerminal(.protocolError("Host event queue overflowed; plugin is producing too fast."))
        return false
      }
      return true
    }

    func emitTerminal(_ event: ExternalPluginProcessEvent) {
      let shouldFinish: Bool = state.withLock { inner in
        guard !inner.finished else { return false }
        inner.finished = true
        inner.pendingTerminal = event
        return true
      }
      guard shouldFinish else { return }
      continuation.finish()
    }

    func finish() {
      let shouldFinish: Bool = state.withLock { inner in
        guard !inner.finished else { return false }
        inner.finished = true
        return true
      }
      if shouldFinish {
        continuation.finish()
      }
    }
  }

  private final class ManagedExternalProcess: ExternalPluginProcess, Sendable {
    private enum ProcessState {
      case starting
      case running(pid: pid_t)
      case reaped
    }

    private struct LifecycleInner {
      var state: ProcessState = .starting
      var terminated = false
    }

    private let executablePath: String
    private let bundleDirectory: String
    private let pluginsDirectory: String?
    private let expectedSHA256: String
    private let dispatcher: EventDispatcher
    private let lifecycle = Mutex(LifecycleInner())
    private let stdinFD = Mutex<Int32>(-1)

    init(
      executablePath: String,
      bundleDirectory: String,
      pluginsDirectory: String?,
      expectedSHA256: String,
      dispatcher: EventDispatcher
    ) {
      self.executablePath = executablePath
      self.bundleDirectory = bundleDirectory
      self.pluginsDirectory = pluginsDirectory
      self.expectedSHA256 = expectedSHA256.lowercased()
      self.dispatcher = dispatcher
    }

    func start() {
      let executablePath = self.executablePath
      let bundleDirectory = self.bundleDirectory
      let pluginsDirectory = self.pluginsDirectory
      let expectedSHA256 = self.expectedSHA256
      let dispatcher = self.dispatcher

      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        guard let self else {
          dispatcher.finish()
          return
        }
        Self.spawnAndMonitor(
          executablePath: executablePath,
          workingDirectory: bundleDirectory,
          pluginsDirectory: pluginsDirectory,
          expectedSHA256: expectedSHA256,
          process: self,
          dispatcher: dispatcher
        )
      }
    }

    @discardableResult
    func send(_ message: ExternalPluginHostMessage) -> Bool {
      let payload: Data
      do {
        payload = try ExternalPluginWireCodec.encodeHostMessage(message)
      } catch {
        return false
      }

      return stdinFD.withLock { fd in
        guard fd >= 0 else { return false }
        return payload.withUnsafeBytes { rawBuffer -> Bool in
          guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return false
          }
          var totalWritten = 0
          let count = rawBuffer.count
          while totalWritten < count {
            let written = Darwin.write(fd, base.advanced(by: totalWritten), count - totalWritten)
            if written > 0 {
              totalWritten += written
            } else if written == -1 && errno == EINTR {
              continue
            } else {
              return false
            }
          }
          return true
        }
      }
    }

    func terminate() {
      closeStdin()
      lifecycle.withLock { inner in
        inner.terminated = true
        if case .running(let pid) = inner.state {
          // Hold the lock across kill() so waitid(WNOWAIT) -> markReaped() cannot race with
          // OS PID reuse before SIGKILL is delivered.
          Self.killProcessGroup(pid)
        }
      }
    }

    private func installStdinFD(_ fd: Int32) {
      let shouldCloseImmediately: Bool = lifecycle.withLock { $0.terminated }
      if shouldCloseImmediately {
        close(fd)
        return
      }
      let previous = stdinFD.withLock { current -> Int32 in
        let old = current
        current = fd
        return old
      }
      if previous >= 0 {
        close(previous)
      }
    }

    private func closeStdin() {
      let fd = stdinFD.withLock { current -> Int32 in
        let old = current
        current = -1
        return old
      }
      if fd >= 0 {
        close(fd)
      }
    }

    private func didSpawn(pid: pid_t) {
      let shouldKill: Bool = lifecycle.withLock { inner in
        inner.state = .running(pid: pid)
        return inner.terminated
      }
      if shouldKill {
        closeStdin()
        Self.killProcessGroup(pid)
      }
    }

    private func wasTerminated() -> Bool {
      lifecycle.withLock { $0.terminated }
    }

    private func markReaped() {
      closeStdin()
      lifecycle.withLock { inner in
        if case .running(let pid) = inner.state {
          // Unconditionally kill the child's process group before marking reaped (even on
          // natural exit or crash) so orphaned grandchildren inheriting stdout/stderr cannot hang
          // pipe drainers forever. The leader zombie is still pinned by waitid(WNOWAIT).
          Self.killProcessGroup(pid)
        }
        inner.state = .reaped
      }
    }

    // MARK: - nonisolated static verification, spawn & pipe monitoring

    private nonisolated static func resolveRealPath(_ path: String) -> String? {
      path.withCString { ptr -> String? in
        guard let raw = realpath(ptr, nil) else { return nil }
        defer { free(raw) }
        return String(cString: raw)
      }
    }

    private struct LaunchFailure: Error {
      let message: String
    }

    private nonisolated static func verifyExecutableBeforeSpawn(
      executablePath: String,
      workingDirectory: String,
      pluginsDirectory: String?,
      expectedSHA256: String
    ) -> Result<String, LaunchFailure> {
      guard let canonicalBundle = resolveRealPath(workingDirectory) else {
        return .failure(LaunchFailure(message: "Plugin bundle path no longer exists."))
      }
      if let pluginsDirectory {
        guard let canonicalRoot = resolveRealPath(pluginsDirectory) else {
          return .failure(LaunchFailure(message: "ExternalPlugins directory no longer exists."))
        }
        guard
          ExternalPluginDiscovery.isStrictlyContained(
            child: URL(fileURLWithPath: canonicalBundle),
            within: URL(fileURLWithPath: canonicalRoot)
          )
        else {
          return .failure(
            LaunchFailure(message: "Plugin bundle resolves outside ExternalPlugins directory."))
        }
      }

      guard let canonicalExecutable = resolveRealPath(executablePath) else {
        return .failure(LaunchFailure(message: "Plugin executable no longer exists."))
      }
      guard
        ExternalPluginDiscovery.isStrictlyContained(
          child: URL(fileURLWithPath: canonicalExecutable),
          within: URL(fileURLWithPath: canonicalBundle)
        )
      else {
        return .failure(
          LaunchFailure(message: "Plugin executable resolves outside its bundle."))
      }

      let execFD = canonicalExecutable.withCString { pathPtr in
        open(pathPtr, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard execFD >= 0 else {
        return .failure(
          LaunchFailure(
            message: "Failed to open executable without following symlinks (errno \(errno))."))
      }
      defer { close(execFD) }

      var st = stat()
      guard fstat(execFD, &st) == 0 else {
        return .failure(
          LaunchFailure(message: "Failed to stat executable descriptor (errno \(errno))."))
      }
      guard (st.st_mode & S_IFMT) == S_IFREG else {
        return .failure(LaunchFailure(message: "Plugin executable is not a regular file."))
      }
      guard (st.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH)) != 0 else {
        return .failure(
          LaunchFailure(message: "Plugin executable does not have execute permission."))
      }

      let actualSHA256: String
      do {
        actualSHA256 = try ExternalPluginSHA256.hexDigest(ofFileDescriptor: execFD).lowercased()
      } catch {
        return .failure(
          LaunchFailure(message: "Failed to verify executable SHA-256 before launch."))
      }
      guard actualSHA256 == expectedSHA256 else {
        return .failure(
          LaunchFailure(message: "Executable SHA-256 changed before launch; re-approval required."))
      }

      return .success(canonicalExecutable)
    }

    private nonisolated static func spawnAndMonitor(
      executablePath: String,
      workingDirectory: String,
      pluginsDirectory: String?,
      expectedSHA256: String,
      process: ManagedExternalProcess,
      dispatcher: EventDispatcher
    ) {
      guard !process.wasTerminated() else {
        process.markReaped()
        dispatcher.finish()
        return
      }

      let verifiedExecutable: String
      switch verifyExecutableBeforeSpawn(
        executablePath: executablePath,
        workingDirectory: workingDirectory,
        pluginsDirectory: pluginsDirectory,
        expectedSHA256: expectedSHA256
      ) {
      case .success(let path):
        verifiedExecutable = path
      case .failure(let error):
        process.markReaped()
        dispatcher.emitTerminal(.launchFailed(error.message))
        return
      }

      var stdinPipe: [Int32] = [-1, -1]
      var stdoutPipe: [Int32] = [-1, -1]
      var stderrPipe: [Int32] = [-1, -1]

      guard pipe(&stdinPipe) == 0 else {
        process.markReaped()
        dispatcher.emitTerminal(.launchFailed("Failed to create stdin pipe."))
        return
      }
      guard pipe(&stdoutPipe) == 0 else {
        close(stdinPipe[0])
        close(stdinPipe[1])
        process.markReaped()
        dispatcher.emitTerminal(.launchFailed("Failed to create stdout pipe."))
        return
      }
      guard pipe(&stderrPipe) == 0 else {
        close(stdinPipe[0])
        close(stdinPipe[1])
        close(stdoutPipe[0])
        close(stdoutPipe[1])
        process.markReaped()
        dispatcher.emitTerminal(.launchFailed("Failed to create stderr pipe."))
        return
      }

      for fd in stdinPipe + stdoutPipe + stderrPipe {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      }
      // Prevent SIGPIPE on host and avoid blocking @MainActor if the child stops reading stdin.
      _ = fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)
      let existingFlags = fcntl(stdinPipe[1], F_GETFL, 0)
      if existingFlags >= 0 {
        _ = fcntl(stdinPipe[1], F_SETFL, existingFlags | O_NONBLOCK)
      }

      var fileActions: posix_spawn_file_actions_t?
      posix_spawn_file_actions_init(&fileActions)
      defer { posix_spawn_file_actions_destroy(&fileActions) }

      posix_spawn_file_actions_addchdir(&fileActions, workingDirectory)
      posix_spawn_file_actions_adddup2(&fileActions, stdinPipe[0], STDIN_FILENO)
      posix_spawn_file_actions_adddup2(&fileActions, stdoutPipe[1], STDOUT_FILENO)
      posix_spawn_file_actions_adddup2(&fileActions, stderrPipe[1], STDERR_FILENO)
      for fd in stdinPipe + stdoutPipe + stderrPipe {
        posix_spawn_file_actions_addclose(&fileActions, fd)
      }

      var spawnAttr: posix_spawnattr_t?
      posix_spawnattr_init(&spawnAttr)
      defer { posix_spawnattr_destroy(&spawnAttr) }
      // Isolate child in its own process group (pgroup = 0 -> pgid == child pid) and avoid
      // inheriting unrelated parent descriptors.
      posix_spawnattr_setflags(
        &spawnAttr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
      posix_spawnattr_setpgroup(&spawnAttr, 0)

      let cArgs: [UnsafeMutablePointer<CChar>?] = [strdup(verifiedExecutable), nil]
      defer {
        for ptr in cArgs {
          if let ptr { free(ptr) }
        }
      }

      var envStrings: [String] = ["LC_ALL=C.UTF-8"]
      let processEnv = ProcessInfo.processInfo.environment
      for key in ["PATH", "HOME", "TMPDIR"] {
        if let value = processEnv[key], !value.contains("\0") {
          envStrings.append("\(key)=\(value)")
        }
      }
      let cEnv: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
      defer {
        for ptr in cEnv {
          if let ptr { free(ptr) }
        }
      }

      var pid: pid_t = 0
      let spawnStatus = verifiedExecutable.withCString { pathPtr in
        posix_spawn(&pid, pathPtr, &fileActions, &spawnAttr, cArgs, cEnv)
      }

      // Close child ends in parent.
      close(stdinPipe[0])
      close(stdoutPipe[1])
      close(stderrPipe[1])

      guard spawnStatus == 0, pid > 0 else {
        close(stdinPipe[1])
        close(stdoutPipe[0])
        close(stderrPipe[0])
        process.markReaped()
        dispatcher.emitTerminal(
          .launchFailed("posix_spawn failed with errno \(spawnStatus)."))
        return
      }

      process.installStdinFD(stdinPipe[1])
      process.didSpawn(pid: pid)

      let stdoutReadFD = stdoutPipe[0]
      let stderrReadFD = stderrPipe[0]
      let group = DispatchGroup()

      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        Self.readStdoutFrames(fd: stdoutReadFD, process: process, dispatcher: dispatcher)
        close(stdoutReadFD)
        group.leave()
      }

      group.enter()
      DispatchQueue.global(qos: .utility).async {
        Self.drainAndDiscard(fd: stderrReadFD)
        close(stderrReadFD)
        group.leave()
      }

      // Peek without reaping first so the PID cannot be reused while terminate() signals it.
      var siginfo = siginfo_t()
      while true {
        let peek = waitid(P_PID, id_t(pid), &siginfo, WEXITED | WNOWAIT)
        if peek == 0 || (peek == -1 && errno != EINTR) {
          break
        }
      }
      process.markReaped()

      var waitStatus: Int32 = 0
      var waitResult: pid_t
      repeat {
        waitResult = waitpid(pid, &waitStatus, 0)
      } while waitResult == -1 && errno == EINTR

      group.wait()

      let exitCode: Int32
      if waitResult == pid {
        if (waitStatus & 0x7F) == 0 {
          exitCode = (waitStatus >> 8) & 0xFF
        } else {
          exitCode = 128 + (waitStatus & 0x7F)
        }
      } else {
        exitCode = -1
      }

      if !process.wasTerminated() {
        dispatcher.emitTerminal(.exited(exitCode: exitCode))
      } else {
        dispatcher.finish()
      }
    }

    private nonisolated static func readStdoutFrames(
      fd: Int32,
      process: ManagedExternalProcess,
      dispatcher: EventDispatcher
    ) {
      var lineBuffer = ExternalPluginLineBuffer(maxLineBytes: ExternalPluginWireCodec.maxLineBytes)
      var buffer = [UInt8](repeating: 0, count: 8192)
      while true {
        let count = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
          guard let baseAddress = rawBuffer.baseAddress else { return -1 }
          return Darwin.read(fd, baseAddress, rawBuffer.count)
        }
        if count > 0 {
          let chunk = Data(buffer[0..<count])
          do {
            let lines = try lineBuffer.append(chunk)
            for line in lines {
              guard !process.wasTerminated() else { return }
              if !dispatcher.enqueueLine(line) {
                process.terminate()
                return
              }
            }
          } catch {
            dispatcher.emitTerminal(.protocolError(error.description))
            process.terminate()
            return
          }
        } else if count == 0 {
          break
        } else if errno != EINTR {
          break
        }
      }
    }

    /// Reads stderr until EOF and discards contents so a verbose plugin never blocks on a full
    /// pipe buffer or consumes unbounded host memory.
    private nonisolated static func drainAndDiscard(fd: Int32) {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
          guard let baseAddress = rawBuffer.baseAddress else { return -1 }
          return Darwin.read(fd, baseAddress, rawBuffer.count)
        }
        if count == 0 {
          break
        } else if count < 0 && errno != EINTR {
          break
        }
      }
    }

    private nonisolated static func killProcessGroup(_ pid: pid_t) {
      guard pid > 0 else { return }
      if kill(-pid, SIGKILL) != 0 && errno != ESRCH {
        _ = kill(pid, SIGKILL)
      }
    }
  }
#endif
