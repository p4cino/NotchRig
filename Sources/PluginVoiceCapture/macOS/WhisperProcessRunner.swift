#if os(macOS)
  import Darwin
  import Foundation
  import ProcessSpawn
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
      let stdoutPipe: PipePair
      let stderrPipe: PipePair
      let wakePipe: PipePair

      do {
        stdoutPipe = try ProcessGroupSpawn.makePipe()
      } catch {
        throw VoiceCaptureError.whisperFailed(code: -1)
      }
      do {
        stderrPipe = try ProcessGroupSpawn.makePipe()
      } catch {
        stdoutPipe.closeBoth()
        throw VoiceCaptureError.whisperFailed(code: -1)
      }
      do {
        wakePipe = try ProcessGroupSpawn.makePipe()
      } catch {
        stdoutPipe.closeBoth()
        stderrPipe.closeBoth()
        throw VoiceCaptureError.whisperFailed(code: -1)
      }

      for fd in [
        stdoutPipe.readFD, stdoutPipe.writeFD,
        stderrPipe.readFD, stderrPipe.writeFD,
        wakePipe.readFD, wakePipe.writeFD,
      ] {
        ProcessGroupSpawn.setNoSigPipe(fd)
      }
      ProcessGroupSpawn.setNonBlocking(stdoutPipe.readFD)
      ProcessGroupSpawn.setNonBlocking(stderrPipe.readFD)
      ProcessGroupSpawn.setNonBlocking(wakePipe.readFD)
      ProcessGroupSpawn.setNonBlocking(wakePipe.writeFD)

      do {
        try Task.checkCancellation()
      } catch {
        stdoutPipe.closeBoth()
        stderrPipe.closeBoth()
        wakePipe.closeBoth()
        throw error
      }

      let pid: pid_t
      do {
        pid = try ProcessGroupSpawn.spawn(
          executablePath: executable,
          arguments: Array(argv.dropFirst()),
          environment: envStrings,
          stdoutFD: stdoutPipe.writeFD,
          stderrFD: stderrPipe.writeFD,
          stdinDevNull: true,
          closeFDs: [
            stdoutPipe.readFD, stdoutPipe.writeFD,
            stderrPipe.readFD, stderrPipe.writeFD,
            wakePipe.readFD, wakePipe.writeFD,
          ],
          resetSignals: SignalReset(
            resetMask: true,
            defaultSignals: [SIGPIPE, SIGTERM, SIGINT]
          )
        )
      } catch ProcessSpawnError.spawnFailed(let rc) {
        stdoutPipe.closeBoth()
        stderrPipe.closeBoth()
        wakePipe.closeBoth()
        throw VoiceCaptureError.whisperFailed(code: rc)
      } catch {
        stdoutPipe.closeBoth()
        stderrPipe.closeBoth()
        wakePipe.closeBoth()
        throw VoiceCaptureError.whisperFailed(code: -1)
      }

      // Close parent's copies of child fds immediately.
      stdoutPipe.closeWrite()
      stderrPipe.closeWrite()

      let proc = ActiveProcess(pid: pid, wakeWriteFD: wakePipe.writeFD)
      activeProcess.withLock { $0 = proc }

      let stdoutReadFD = stdoutPipe.readFD
      let stderrReadFD = stderrPipe.readFD
      let wakeReadFD = wakePipe.readFD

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
          let peek = ProcessGroupSpawn.waitForExitWithoutReaping(pid: pid)

          guard peek == .exited else {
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
            if s.stopReason != nil {
              ProcessGroupSpawn.signalGroup(pid, signal: SIGKILL)
            }
          }

          let reaped = ProcessGroupSpawn.reap(pid: pid)
          let code =
            reaped.reaped == pid ? ProcessGroupSpawn.decodeExitCode(reaped.status) : -1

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
  }
#endif
