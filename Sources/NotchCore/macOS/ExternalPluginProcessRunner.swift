#if os(macOS)
  import Darwin
  import Foundation
  import Synchronization

  /// Hardened out-of-process runner for external `.notchplugin` executables.
  ///
  /// - Spawns executables directly via `posix_spawn` with zero shell involvement.
  /// - Isolates each plugin in its own process group (`POSIX_SPAWN_SETPGROUP`, `pgroup = 0`) and
  ///   prevents inheriting unrelated parent file descriptors (`POSIX_SPAWN_CLOEXEC_DEFAULT`).
  /// - Passes a minimal clean environment (`LC_ALL`, `PATH`, `HOME`, `TMPDIR` only).
  /// - Sets `F_SETNOSIGPIPE` and `O_NONBLOCK` on the host's stdin pipe so a crashed or stalled
  ///   child can never crash or block the main actor.
  /// - Reaps strictly in `waitid(WEXITED | WNOWAIT)` → `killpg` under lock → `waitpid` order to
  ///   eliminate PID-reuse races and prevent orphaned grandchildren.
  @MainActor
  public final class ExternalPluginProcessRunner: ExternalPluginProcessHost {
    public init() {}

    public func launch(
      plugin: DiscoveredExternalPlugin,
      onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
    ) -> (any ExternalPluginProcess)? {
      let handle = ManagedExternalProcess(
        executablePath: plugin.executableURL.path,
        bundleDirectory: plugin.bundleURL.path,
        onEvent: onEvent
      )
      handle.start()
      return handle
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
    private let onEvent: @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
    private let lifecycle = Mutex(LifecycleInner())
    private let stdinFD = Mutex<Int32>(-1)

    init(
      executablePath: String,
      bundleDirectory: String,
      onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
    ) {
      self.executablePath = executablePath
      self.bundleDirectory = bundleDirectory
      self.onEvent = onEvent
    }

    func start() {
      let executablePath = self.executablePath
      let bundleDirectory = self.bundleDirectory
      let onEvent = self.onEvent

      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        guard let self else { return }
        Self.spawnAndMonitor(
          executablePath: executablePath,
          workingDirectory: bundleDirectory,
          process: self,
          onEvent: onEvent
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
        if inner.terminated, case .running(let pid) = inner.state {
          // Ensure any surviving grandchild holding stdout/stderr open is terminated before
          // waiting for drain threads to exit.
          Self.killProcessGroup(pid)
        }
        inner.state = .reaped
      }
    }

    // MARK: - nonisolated static spawn & pipe monitoring

    private nonisolated static func emit(
      _ event: ExternalPluginProcessEvent,
      to onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
    ) {
      Task { @MainActor in
        onEvent(event)
      }
    }

    private nonisolated static func spawnAndMonitor(
      executablePath: String,
      workingDirectory: String,
      process: ManagedExternalProcess,
      onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
    ) {
      guard !process.wasTerminated() else {
        process.markReaped()
        return
      }
      guard FileManager.default.isExecutableFile(atPath: executablePath) else {
        process.markReaped()
        emit(.launchFailed("Executable is missing or not runnable."), to: onEvent)
        return
      }

      var stdinPipe: [Int32] = [-1, -1]
      var stdoutPipe: [Int32] = [-1, -1]
      var stderrPipe: [Int32] = [-1, -1]

      guard pipe(&stdinPipe) == 0 else {
        process.markReaped()
        emit(.launchFailed("Failed to create stdin pipe."), to: onEvent)
        return
      }
      guard pipe(&stdoutPipe) == 0 else {
        close(stdinPipe[0])
        close(stdinPipe[1])
        process.markReaped()
        emit(.launchFailed("Failed to create stdout pipe."), to: onEvent)
        return
      }
      guard pipe(&stderrPipe) == 0 else {
        close(stdinPipe[0])
        close(stdinPipe[1])
        close(stdoutPipe[0])
        close(stdoutPipe[1])
        process.markReaped()
        emit(.launchFailed("Failed to create stderr pipe."), to: onEvent)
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

      let cArgs: [UnsafeMutablePointer<CChar>?] = [strdup(executablePath), nil]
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
      let spawnStatus = executablePath.withCString { pathPtr in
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
        emit(
          .launchFailed("posix_spawn failed with errno \(spawnStatus)."),
          to: onEvent
        )
        return
      }

      process.installStdinFD(stdinPipe[1])
      process.didSpawn(pid: pid)

      let stdoutReadFD = stdoutPipe[0]
      let stderrReadFD = stderrPipe[0]
      let group = DispatchGroup()

      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        Self.readStdoutFrames(fd: stdoutReadFD, process: process, onEvent: onEvent)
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
        emit(.exited(exitCode: exitCode), to: onEvent)
      }
    }

    private nonisolated static func readStdoutFrames(
      fd: Int32,
      process: ManagedExternalProcess,
      onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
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
              emit(.line(line), to: onEvent)
            }
          } catch {
            emit(.protocolError(error.description), to: onEvent)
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
