#if os(macOS)
  import Darwin
  import Foundation
  import Synchronization

  /// Spawns a local executable directly via `posix_spawn` with NO shell, in its own process group,
  /// with bounded concurrent stdout/stderr draining, `waitid(WNOWAIT)` before reaping to eliminate
  /// PID-reuse races, and immediate `SIGKILL` to the process group on cancellation or `stop()`.
  final class WhisperProcessRunner: Sendable {
    static let defaultTimeout: TimeInterval = 60

    struct Output: Sendable {
      let exitCode: Int32
      let stdout: Data
      let stderr: Data
    }

    private enum StopReason: Sendable {
      case cancelled
      case timedOut
      case outputTooLarge
    }

    private enum ProcessState: Sendable {
      case running
      case exiting
      case reaped
    }

    private final class ActiveProcess: Sendable {
      struct State {
        var processState: ProcessState = .running
        var stopReason: StopReason?
        var exitCode: Int32 = -1
        var pid: pid_t
        var wakeWriteFD: Int32
      }

      let state: Mutex<State>

      init(pid: pid_t, wakeWriteFD: Int32) {
        self.state = Mutex(State(pid: pid, wakeWriteFD: wakeWriteFD))
      }

      func killGroup(reason: StopReason) {
        state.withLock { s in
          if s.stopReason == nil { s.stopReason = reason }
          // Signal inside the lock while the leader is still `.running` so the wait thread
          // cannot reap it via `waitpid` and recycle the PGID before `kill(-pid, SIGKILL)`.
          if s.processState == .running, s.pid > 1 {
            kill(-s.pid, SIGKILL)
          }
          if s.wakeWriteFD >= 0 {
            var byte: UInt8 = 1
            _ = write(s.wakeWriteFD, &byte, 1)
          }
        }
      }

      func wakeReader() {
        state.withLock { s in
          if s.wakeWriteFD >= 0 {
            var byte: UInt8 = 1
            _ = write(s.wakeWriteFD, &byte, 1)
          }
        }
      }

      func closeWakeWrite() {
        state.withLock { s in
          if s.wakeWriteFD >= 0 {
            close(s.wakeWriteFD)
            s.wakeWriteFD = -1
          }
        }
      }
    }

    private let activeProcess = Mutex<ActiveProcess?>(nil)

    /// Immediately sends `SIGKILL` to the running process group (if any). Safe to call from `stop()`.
    func killImmediately() {
      let proc = activeProcess.withLock { $0 }
      proc?.killGroup(reason: .cancelled)
    }

    /// Runs `argv[0]` with `argv` directly (NO shell) and a minimal sanitized environment.
    func run(
      argv: [String],
      timeout: TimeInterval = defaultTimeout,
      maxStdoutBytes: Int = WhisperOutputParser.maximumOutputBytes,
      maxStderrBytes: Int = WhisperOutputParser.maximumErrorBytes
    ) async throws -> Output {
      guard let executable = argv.first, !executable.isEmpty else {
        throw VoiceCaptureError.whisperNotConfigured
      }

      let envStrings = Self.sanitizedEnvironment()
      var stdoutPipe: [Int32] = [-1, -1]
      var stderrPipe: [Int32] = [-1, -1]
      var wakePipe: [Int32] = [-1, -1]

      guard pipe(&stdoutPipe) == 0 else {
        throw VoiceCaptureError.whisperFailed(code: -1)
      }
      guard pipe(&stderrPipe) == 0 else {
        Self.closePair(stdoutPipe)
        throw VoiceCaptureError.whisperFailed(code: -1)
      }
      guard pipe(&wakePipe) == 0 else {
        Self.closePair(stdoutPipe)
        Self.closePair(stderrPipe)
        throw VoiceCaptureError.whisperFailed(code: -1)
      }

      for fd in [
        stdoutPipe[0], stdoutPipe[1], stderrPipe[0], stderrPipe[1], wakePipe[0], wakePipe[1],
      ] {
        Self.configurePipeFD(fd)
      }
      Self.setNonBlocking(stdoutPipe[0])
      Self.setNonBlocking(stderrPipe[0])
      Self.setNonBlocking(wakePipe[0])
      Self.setNonBlocking(wakePipe[1])

      let devNull = open("/dev/null", O_RDONLY | O_CLOEXEC)
      guard devNull >= 0 else {
        Self.closePair(stdoutPipe)
        Self.closePair(stderrPipe)
        Self.closePair(wakePipe)
        throw VoiceCaptureError.whisperFailed(code: -1)
      }

      do {
        try Task.checkCancellation()
      } catch {
        close(devNull)
        Self.closePair(stdoutPipe)
        Self.closePair(stderrPipe)
        Self.closePair(wakePipe)
        throw error
      }

      let pid: pid_t
      do {
        pid = try Self.spawn(
          executable: executable,
          argv: argv,
          envp: envStrings,
          stdinFD: devNull,
          stdoutWriteFD: stdoutPipe[1],
          stderrWriteFD: stderrPipe[1]
        )
      } catch {
        close(devNull)
        Self.closePair(stdoutPipe)
        Self.closePair(stderrPipe)
        Self.closePair(wakePipe)
        throw error
      }

      // Close parent's copies of child fds immediately.
      close(devNull)
      close(stdoutPipe[1])
      close(stderrPipe[1])

      let proc = ActiveProcess(pid: pid, wakeWriteFD: wakePipe[1])
      activeProcess.withLock { $0 = proc }

      let stdoutReadFD = stdoutPipe[0]
      let stderrReadFD = stderrPipe[0]
      let wakeReadFD = wakePipe[0]

      defer {
        proc.killGroup(reason: .cancelled)
        activeProcess.withLock { current in
          if current === proc { current = nil }
        }
        proc.closeWakeWrite()
      }

      let watchdog = Task {
        try? await Task.sleep(for: .seconds(timeout))
        guard !Task.isCancelled else { return }
        proc.killGroup(reason: .timedOut)
      }
      defer { watchdog.cancel() }

      let drainResult = await withTaskCancellationHandler {
        await Self.drainAndWait(
          proc: proc,
          stdoutReadFD: stdoutReadFD,
          stderrReadFD: stderrReadFD,
          wakeReadFD: wakeReadFD,
          maxStdoutBytes: maxStdoutBytes,
          maxStderrBytes: maxStderrBytes
        )
      } onCancel: {
        proc.killGroup(reason: .cancelled)
      }

      let stopReason = proc.state.withLock { $0.stopReason }
      if let stopReason {
        switch stopReason {
        case .cancelled: throw CancellationError()
        case .timedOut: throw VoiceCaptureError.whisperTimedOut
        case .outputTooLarge: throw VoiceCaptureError.whisperOutputTooLarge
        }
      }
      guard drainResult.exitCode == 0 else {
        throw VoiceCaptureError.whisperFailed(code: drainResult.exitCode)
      }
      return drainResult
    }

    // MARK: POSIX Spawn

    private nonisolated static func spawn(
      executable: String,
      argv: [String],
      envp: [String],
      stdinFD: Int32,
      stdoutWriteFD: Int32,
      stderrWriteFD: Int32
    ) throws -> pid_t {
      var fileActions: posix_spawn_file_actions_t?
      posix_spawn_file_actions_init(&fileActions)
      defer { posix_spawn_file_actions_destroy(&fileActions) }

      posix_spawn_file_actions_adddup2(&fileActions, stdinFD, STDIN_FILENO)
      posix_spawn_file_actions_adddup2(&fileActions, stdoutWriteFD, STDOUT_FILENO)
      posix_spawn_file_actions_adddup2(&fileActions, stderrWriteFD, STDERR_FILENO)

      var attrs: posix_spawnattr_t?
      posix_spawnattr_init(&attrs)
      defer { posix_spawnattr_destroy(&attrs) }

      let flags: Int32 =
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        | POSIX_SPAWN_CLOEXEC_DEFAULT
      posix_spawnattr_setflags(&attrs, Int16(flags))
      posix_spawnattr_setpgroup(&attrs, 0)

      var emptyMask = sigset_t()
      sigemptyset(&emptyMask)
      posix_spawnattr_setsigmask(&attrs, &emptyMask)

      var defaultSignals = sigset_t()
      sigemptyset(&defaultSignals)
      sigaddset(&defaultSignals, SIGPIPE)
      sigaddset(&defaultSignals, SIGTERM)
      sigaddset(&defaultSignals, SIGINT)
      posix_spawnattr_setsigdefault(&attrs, &defaultSignals)

      let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
      let cEnv: [UnsafeMutablePointer<CChar>?] = envp.map { strdup($0) } + [nil]
      defer {
        for ptr in cArgs { free(ptr) }
        for ptr in cEnv { free(ptr) }
      }

      var pid: pid_t = 0
      let rc = executable.withCString { pathPtr in
        posix_spawn(&pid, pathPtr, &fileActions, &attrs, cArgs, cEnv)
      }
      guard rc == 0, pid > 0 else {
        throw VoiceCaptureError.whisperFailed(code: rc)
      }
      return pid
    }

    // MARK: Reader & waitid(WNOWAIT) Reaper

    private nonisolated static func drainAndWait(
      proc: ActiveProcess,
      stdoutReadFD: Int32,
      stderrReadFD: Int32,
      wakeReadFD: Int32,
      maxStdoutBytes: Int,
      maxStderrBytes: Int
    ) async -> Output {
      await withCheckedContinuation { continuation in
        let readerGroup = DispatchGroup()
        let outBox = Mutex(Data())
        let errBox = Mutex(Data())

        readerGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
          defer {
            close(stdoutReadFD)
            close(stderrReadFD)
            close(wakeReadFD)
            readerGroup.leave()
          }
          var outOpen = true
          var errOpen = true
          var outData = Data()
          var errData = Data()
          var buffer = [UInt8](repeating: 0, count: 8192)
          var postExitDeadline: ContinuousClock.Instant?

          while outOpen || errOpen {
            var fds: [pollfd] = []
            var outIdx = -1
            var errIdx = -1
            var wakeIdx = -1

            if outOpen {
              outIdx = fds.count
              fds.append(pollfd(fd: stdoutReadFD, events: Int16(POLLIN | POLLHUP), revents: 0))
            }
            if errOpen {
              errIdx = fds.count
              fds.append(pollfd(fd: stderrReadFD, events: Int16(POLLIN | POLLHUP), revents: 0))
            }
            wakeIdx = fds.count
            fds.append(pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0))

            let pollTimeoutMs: Int32 = postExitDeadline == nil ? 200 : 25
            let ready = fds.withUnsafeMutableBufferPointer { ptr in
              poll(ptr.baseAddress, nfds_t(ptr.count), pollTimeoutMs)
            }
            if ready < 0 {
              if errno == EINTR { continue }
              break
            }

            if wakeIdx >= 0, (fds[wakeIdx].revents & Int16(POLLIN)) != 0 {
              var drain = [UInt8](repeating: 0, count: 64)
              while read(wakeReadFD, &drain, drain.count) > 0 {}
            }

            let (stopReason, isReaped) = proc.state.withLock {
              ($0.stopReason, $0.processState == .reaped)
            }
            if stopReason != nil {
              break
            }
            if isReaped, postExitDeadline == nil {
              postExitDeadline = ContinuousClock.now.advanced(by: .milliseconds(250))
            }

            if outOpen, outIdx >= 0, fds[outIdx].revents != 0 || isReaped {
              while outOpen {
                let n = read(stdoutReadFD, &buffer, buffer.count)
                if n > 0 {
                  if outData.count + n > maxStdoutBytes {
                    proc.killGroup(reason: .outputTooLarge)
                    outOpen = false
                    errOpen = false
                    break
                  }
                  outData.append(contentsOf: buffer[0..<n])
                } else if n == 0 {
                  outOpen = false
                } else if errno == EINTR {
                  continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                  break
                } else {
                  outOpen = false
                }
              }
            }

            if errOpen, errIdx >= 0, fds[errIdx].revents != 0 || isReaped {
              while errOpen {
                let n = read(stderrReadFD, &buffer, buffer.count)
                if n > 0 {
                  if errData.count < maxStderrBytes {
                    let take = min(n, maxStderrBytes - errData.count)
                    errData.append(contentsOf: buffer[0..<take])
                  }
                } else if n == 0 {
                  errOpen = false
                } else if errno == EINTR {
                  continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                  break
                } else {
                  errOpen = false
                }
              }
            }

            if let deadline = postExitDeadline, ContinuousClock.now >= deadline {
              break
            }
          }

          outBox.withLock { $0 = outData }
          errBox.withLock { $0 = errData }
        }

        // Dedicated wait thread using waitid(WNOWAIT) before reaping to prevent PID-reuse races.
        DispatchQueue.global(qos: .userInitiated).async {
          let pid = proc.state.withLock { $0.pid }
          var siginfo = siginfo_t()
          var waitIDSucceeded = false
          while true {
            siginfo = siginfo_t()
            let rc = waitid(P_PID, id_t(pid), &siginfo, WEXITED | WNOWAIT)
            if rc == 0 {
              waitIDSucceeded = true
              break
            }
            if errno == EINTR { continue }
            break
          }

          guard waitIDSucceeded else {
            proc.state.withLock { s in
              s.processState = .reaped
              s.exitCode = -1
            }
            proc.wakeReader()
            readerGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
              let stdout = outBox.withLock { $0 }
              let stderr = errBox.withLock { $0 }
              continuation.resume(returning: Output(exitCode: -1, stdout: stdout, stderr: stderr))
            }
            return
          }

          // Leader is still an unreaped zombie here, so killing -pid cannot hit a recycled PGID.
          proc.state.withLock { s in
            if s.processState == .running {
              s.processState = .exiting
            }
            if s.stopReason != nil, pid > 1 {
              kill(-pid, SIGKILL)
            }
          }

          var status: Int32 = 0
          var waitPIDRC: pid_t = -1
          while true {
            waitPIDRC = waitpid(pid, &status, 0)
            if waitPIDRC >= 0 || errno != EINTR { break }
          }

          let code: Int32
          if waitPIDRC < 0 {
            code = -1
          } else if (status & 0x7f) == 0 {
            code = (status >> 8) & 0xff
          } else {
            code = 128 + (status & 0x7f)
          }

          proc.state.withLock { s in
            s.processState = .reaped
            s.exitCode = code
          }
          proc.wakeReader()

          readerGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
            let stdout = outBox.withLock { $0 }
            let stderr = errBox.withLock { $0 }
            continuation.resume(returning: Output(exitCode: code, stdout: stdout, stderr: stderr))
          }
        }
      }
    }

    // MARK: Environment & FD helpers

    private nonisolated static func sanitizedEnvironment() -> [String] {
      let env = ProcessInfo.processInfo.environment
      var result = [
        "PATH=/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",
        "LANG=C.UTF-8",
      ]
      if let home = env["HOME"], !home.isEmpty, home.hasPrefix("/"), !home.utf8.contains(0) {
        result.append("HOME=\(home)")
      }
      if let tmp = env["TMPDIR"], !tmp.isEmpty, tmp.hasPrefix("/"), !tmp.utf8.contains(0) {
        result.append("TMPDIR=\(tmp)")
      }
      return result
    }

    private nonisolated static func configurePipeFD(_ fd: Int32) {
      _ = fcntl(fd, F_SETFD, fcntl(fd, F_GETFD) | FD_CLOEXEC)
      _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }

    private nonisolated static func setNonBlocking(_ fd: Int32) {
      _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    private nonisolated static func closePair(_ pair: [Int32]) {
      for fd in pair where fd >= 0 { close(fd) }
    }
  }
#endif
