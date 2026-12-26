#if os(macOS)
  import Darwin
  import Foundation
  import Synchronization

  /// macOS process runner backed by `posix_spawn`.
  ///
  /// - Guarantees the child leads its own process group (`POSIX_SPAWN_SETPGROUP`, `pgroup = 0`).
  /// - Resets blocked signals (`POSIX_SPAWN_SETSIGMASK`) and default dispositions
  ///   (`POSIX_SPAWN_SETSIGDEF`) so tools like `yes | head` receive `SIGPIPE` normally.
  /// - Uses `POSIX_SPAWN_CLOEXEC_DEFAULT` and explicit `FD_CLOEXEC` on parent pipe fds.
  /// - Reads combined stdout/stderr on a dedicated thread via `poll()` with a wake pipe.
  /// - Uses `waitid(WEXITED | WNOWAIT)` before updating `Mutex` state and calling `waitpid`,
  ///   eliminating PID-reuse races when signaling `-pgid`.
  struct MacTerminalProcessRunner: TerminalProcessRunner {
    let gracePeriod: DispatchTimeInterval

    init(gracePeriod: DispatchTimeInterval = .milliseconds(1500)) {
      self.gracePeriod = gracePeriod
    }

    func launch(_ spec: TerminalProcessSpec) throws -> any TerminalProcessHandle {
      try MacTerminalProcessHandle.launch(spec: spec, gracePeriod: gracePeriod)
    }
  }

  private final class MacTerminalProcessHandle: TerminalProcessHandle, Sendable {
    private enum Lifecycle: Sendable {
      case running(pid: pid_t)
      case terminating(pid: pid_t, isImmediateKill: Bool)
      case exited(exitCode: Int32)
    }

    private struct MutableState: Sendable {
      var lifecycle: Lifecycle
      var buffer = TerminalOutputBuffer()
      var wasCancelled = false
      var leaderExited = false
      var readerFinished = false
    }

    let outputSnapshots: AsyncStream<TerminalOutputSnapshot>
    private let snapshotContinuation: AsyncStream<TerminalOutputSnapshot>.Continuation
    private let completionStream: AsyncStream<TerminalProcessResult>
    private let completionContinuation: AsyncStream<TerminalProcessResult>.Continuation
    private let state: Mutex<MutableState>
    private let gracePeriod: DispatchTimeInterval
    private let wakeWriteFD: Int32

    private init(
      pid: pid_t,
      wakeWriteFD: Int32,
      gracePeriod: DispatchTimeInterval,
      outputSnapshots: AsyncStream<TerminalOutputSnapshot>,
      snapshotContinuation: AsyncStream<TerminalOutputSnapshot>.Continuation,
      completionStream: AsyncStream<TerminalProcessResult>,
      completionContinuation: AsyncStream<TerminalProcessResult>.Continuation
    ) {
      self.wakeWriteFD = wakeWriteFD
      self.gracePeriod = gracePeriod
      self.outputSnapshots = outputSnapshots
      self.snapshotContinuation = snapshotContinuation
      self.completionStream = completionStream
      self.completionContinuation = completionContinuation
      self.state = Mutex(MutableState(lifecycle: .running(pid: pid)))
    }

    static func launch(
      spec: TerminalProcessSpec,
      gracePeriod: DispatchTimeInterval
    ) throws -> MacTerminalProcessHandle {
      var outputPipe: [Int32] = [-1, -1]
      guard pipe(&outputPipe) == 0 else {
        throw TerminalLaunchError.pipeFailed(errnoCode: errno)
      }
      var readFD = outputPipe[0]
      var writeFD = outputPipe[1]

      var wakePipe: [Int32] = [-1, -1]
      guard pipe(&wakePipe) == 0 else {
        let code = errno
        close(readFD)
        close(writeFD)
        throw TerminalLaunchError.pipeFailed(errnoCode: code)
      }
      let wakeReadFD = wakePipe[0]
      let wakeWriteFD = wakePipe[1]

      // Ensure parent descriptors never leak into unrelated child processes.
      setCloseOnExec(readFD)
      setCloseOnExec(writeFD)
      setCloseOnExec(wakeReadFD)
      setCloseOnExec(wakeWriteFD)
      // Never kill the host process with SIGPIPE if the reader closes wakeReadFD before wakeReader().
      _ = fcntl(wakeWriteFD, F_SETNOSIGPIPE, 1)

      // Ensure writeFD won't collide with stdin/stdout/stderr during dup2.
      if writeFD <= STDERR_FILENO {
        let moved = fcntl(writeFD, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        if moved >= 0 {
          close(writeFD)
          writeFD = moved
        }
      }
      if readFD <= STDERR_FILENO {
        let moved = fcntl(readFD, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        if moved >= 0 {
          close(readFD)
          readFD = moved
        }
      }

      var fileActions: posix_spawn_file_actions_t?
      posix_spawn_file_actions_init(&fileActions)
      defer { posix_spawn_file_actions_destroy(&fileActions) }

      posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
      posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
      posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDERR_FILENO)
      posix_spawn_file_actions_addclose(&fileActions, readFD)
      posix_spawn_file_actions_addclose(&fileActions, writeFD)
      posix_spawn_file_actions_addclose(&fileActions, wakeReadFD)
      posix_spawn_file_actions_addclose(&fileActions, wakeWriteFD)
      spec.workingDirectory.withCString { cwd in
        _ = posix_spawn_file_actions_addchdir(&fileActions, cwd)
      }

      var attrs: posix_spawnattr_t?
      posix_spawnattr_init(&attrs)
      defer { posix_spawnattr_destroy(&attrs) }

      let flags = Int16(
        POSIX_SPAWN_SETPGROUP
          | POSIX_SPAWN_SETSIGMASK
          | POSIX_SPAWN_SETSIGDEF
          | POSIX_SPAWN_CLOEXEC_DEFAULT
      )
      posix_spawnattr_setflags(&attrs, flags)
      posix_spawnattr_setpgroup(&attrs, 0)

      var emptyMask = sigset_t()
      sigemptyset(&emptyMask)
      posix_spawnattr_setsigmask(&attrs, &emptyMask)

      var defaultSignals = sigset_t()
      sigfillset(&defaultSignals)
      posix_spawnattr_setsigdefault(&attrs, &defaultSignals)

      // Duplicate argv and envp C strings safely for the duration of posix_spawn.
      let argvStrings = [spec.executable] + spec.arguments
      var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
      argv.append(nil)
      defer {
        for ptr in argv { free(ptr) }
      }

      let envStrings = spec.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
      var envp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
      envp.append(nil)
      defer {
        for ptr in envp { free(ptr) }
      }

      var childPID: pid_t = 0
      let spawnStatus = spec.executable.withCString { exePath in
        argv.withUnsafeMutableBufferPointer { argvBuf in
          envp.withUnsafeMutableBufferPointer { envpBuf in
            posix_spawn(
              &childPID,
              exePath,
              &fileActions,
              &attrs,
              argvBuf.baseAddress,
              envpBuf.baseAddress
            )
          }
        }
      }

      // Parent no longer needs the child's write end.
      close(writeFD)

      guard spawnStatus == 0 else {
        close(readFD)
        close(wakeReadFD)
        close(wakeWriteFD)
        throw TerminalLaunchError.spawnFailed(errnoCode: spawnStatus)
      }

      let (snapshots, snapshotContinuation) = AsyncStream<TerminalOutputSnapshot>.makeStream(
        bufferingPolicy: .bufferingNewest(1))
      let (completionStream, completionContinuation) = AsyncStream<TerminalProcessResult>
        .makeStream(bufferingPolicy: .bufferingNewest(1))

      let handle = MacTerminalProcessHandle(
        pid: childPID,
        wakeWriteFD: wakeWriteFD,
        gracePeriod: gracePeriod,
        outputSnapshots: snapshots,
        snapshotContinuation: snapshotContinuation,
        completionStream: completionStream,
        completionContinuation: completionContinuation
      )

      handle.startReaderThread(readFD: readFD, wakeReadFD: wakeReadFD)
      handle.startWaitThread(pid: childPID)
      return handle
    }

    func waitForCompletion() async -> TerminalProcessResult {
      for await result in completionStream {
        return result
      }
      return snapshotResult(exitCode: -1)
    }

    func cancel() {
      let shouldScheduleKill = Self.beginGracefulTermination(state: state)
      guard shouldScheduleKill else { return }
      Self.scheduleEscalationKill(handle: self, gracePeriod: gracePeriod)
    }

    func killImmediately() {
      let shouldWake = state.withLock { s -> Bool in
        switch s.lifecycle {
        case .running(let pid), .terminating(let pid, _):
          s.wasCancelled = true
          s.lifecycle = .terminating(pid: pid, isImmediateKill: true)
          Self.signalGroup(SIGKILL, pid: pid)
          return true
        case .exited:
          return false
        }
      }
      if shouldWake {
        wakeReader()
      }
    }

    deinit {
      close(wakeWriteFD)
    }

    // MARK: Nonisolated static helpers (safe off MainActor)

    private nonisolated static func beginGracefulTermination(
      state: borrowing Mutex<MutableState>
    ) -> Bool {
      state.withLock { s in
        guard case .running(let pid) = s.lifecycle else { return false }
        s.wasCancelled = true
        s.lifecycle = .terminating(pid: pid, isImmediateKill: false)
        Self.signalGroup(SIGTERM, pid: pid)
        return true
      }
    }

    private nonisolated static func scheduleEscalationKill(
      handle: MacTerminalProcessHandle,
      gracePeriod: DispatchTimeInterval
    ) {
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + gracePeriod) {
        [weak handle] in
        guard let handle else { return }
        let didKill = handle.state.withLock { s -> Bool in
          guard case .terminating(let pid, _) = s.lifecycle else { return false }
          Self.signalGroup(SIGKILL, pid: pid)
          return true
        }
        if didKill {
          handle.wakeReader()
        }
      }
    }

    private nonisolated static func signalGroup(_ sig: Int32, pid: pid_t) {
      // Child was spawned with POSIX_SPAWN_SETPGROUP (pgroup = 0), so -pid targets its group.
      if kill(-pid, sig) != 0, errno == ESRCH {
        return
      }
    }

    private nonisolated static func setCloseOnExec(_ fd: Int32) {
      let current = fcntl(fd, F_GETFD)
      if current >= 0 {
        _ = fcntl(fd, F_SETFD, current | FD_CLOEXEC)
      }
    }

    // MARK: Reader & Wait threads

    private func startReaderThread(readFD: Int32, wakeReadFD: Int32) {
      let thread = Thread { [weak self] in
        defer {
          close(readFD)
          close(wakeReadFD)
        }
        Self.readLoop(readFD: readFD, wakeReadFD: wakeReadFD, handle: self)
      }
      thread.name = "dev.notchhub.terminal-reader"
      thread.start()
    }

    private func startWaitThread(pid: pid_t) {
      let thread = Thread { [weak self] in
        Self.waitLoop(pid: pid, handle: self)
      }
      thread.name = "dev.notchhub.terminal-wait"
      thread.start()
    }

    private nonisolated static func readLoop(
      readFD: Int32,
      wakeReadFD: Int32,
      handle: MacTerminalProcessHandle?
    ) {
      var buffer = [UInt8](repeating: 0, count: 16 * 1024)
      // Start at 0 so the very first output chunk emits immediately without throttling delay.
      var lastEmitTime: UInt64 = 0
      var hasPendingSnapshot = false
      let emitIntervalNs: UInt64 = 50_000_000  // 20 Hz UI updates max

      while true {
        let shouldUseShortDrain = handle?.state.withLock { $0.leaderExited } ?? true
        let timeoutMs: Int32 = shouldUseShortDrain ? 250 : (hasPendingSnapshot ? 50 : -1)

        var fds = [
          pollfd(fd: readFD, events: Int16(POLLIN), revents: 0),
          pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
        ]
        let pollResult = poll(&fds, nfds_t(fds.count), timeoutMs)
        if pollResult < 0 {
          if errno == EINTR { continue }
          break
        }
        if pollResult == 0 {
          if !shouldUseShortDrain && hasPendingSnapshot, let handle {
            hasPendingSnapshot = false
            lastEmitTime = DispatchTime.now().uptimeNanoseconds
            let snapshot = handle.state.withLock { s in
              TerminalOutputSnapshot(
                output: s.buffer.sanitizedString(),
                wasTruncated: s.buffer.wasTruncated
              )
            }
            handle.snapshotContinuation.yield(snapshot)
            continue
          }
          // Leader exited and drain window elapsed; stop waiting on orphaned pipe holders.
          break
        }

        if (fds[0].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
          let count = buffer.withUnsafeMutableBytes { raw in
            read(readFD, raw.baseAddress, raw.count)
          }
          if count > 0, let handle {
            let chunk = Data(buffer[..<count])
            let snapshot: TerminalOutputSnapshot? = handle.state.withLock { s in
              s.buffer.append(chunk)
              let nowNs = DispatchTime.now().uptimeNanoseconds
              if lastEmitTime == 0 || nowNs &- lastEmitTime >= emitIntervalNs {
                lastEmitTime = nowNs
                hasPendingSnapshot = false
                return TerminalOutputSnapshot(
                  output: s.buffer.sanitizedString(),
                  wasTruncated: s.buffer.wasTruncated
                )
              }
              hasPendingSnapshot = true
              return nil
            }
            if let snapshot {
              handle.snapshotContinuation.yield(snapshot)
            }
            continue
          } else if count == 0 {
            break
          } else if errno == EINTR {
            continue
          } else {
            break
          }
        }

        if (fds[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
          // Drain briefly any bytes already sitting in readFD before exiting.
          var drain = [UInt8](repeating: 0, count: 8192)
          let count = drain.withUnsafeMutableBytes { raw in
            read(readFD, raw.baseAddress, raw.count)
          }
          if count > 0, let handle {
            handle.state.withLock { $0.buffer.append(Data(drain[..<count])) }
          }
          break
        }
      }

      guard let handle else { return }
      let finalSnapshot = handle.state.withLock { s in
        s.readerFinished = true
        return TerminalOutputSnapshot(
          output: s.buffer.sanitizedString(),
          wasTruncated: s.buffer.wasTruncated
        )
      }
      handle.snapshotContinuation.yield(finalSnapshot)
      handle.snapshotContinuation.finish()
      handle.finishIfReady()
    }

    private nonisolated static func waitLoop(pid: pid_t, handle: MacTerminalProcessHandle?) {
      // Wait WITHOUT reaping first (WNOWAIT) so our Mutex prevents PID-reuse races.
      var siginfo = siginfo_t()
      while true {
        let result = waitid(P_PID, id_t(pid), &siginfo, WEXITED | WNOWAIT)
        if result == 0 { break }
        if errno == EINTR { continue }
        break
      }

      let exitCode: Int32
      if let handle {
        // Ensure any surviving descendants in a cancelled/killed process group are terminated
        // while the leader's PID still reserves the process group ID.
        let killGroup = handle.state.withLock { s -> Bool in
          if case .terminating = s.lifecycle {
            return true
          }
          return false
        }
        if killGroup {
          signalGroup(SIGKILL, pid: pid)
        }

        var status: Int32 = 0
        while true {
          let reaped = waitpid(pid, &status, 0)
          if reaped == pid || (reaped < 0 && errno != EINTR) { break }
        }
        exitCode = decodeExitCode(status)

        handle.state.withLock { s in
          s.lifecycle = .exited(exitCode: exitCode)
          s.leaderExited = true
        }
        handle.wakeReader()
        handle.finishIfReady()
      } else {
        var status: Int32 = 0
        _ = waitpid(pid, &status, 0)
      }
    }

    private nonisolated static func decodeExitCode(_ status: Int32) -> Int32 {
      // Standard POSIX wait status decoding.
      let signal = status & 0x7F
      if signal == 0 {
        return (status >> 8) & 0xFF
      }
      return 128 + signal
    }

    private func wakeReader() {
      var byte: UInt8 = 1
      _ = write(wakeWriteFD, &byte, 1)
    }

    private func finishIfReady() {
      let result: TerminalProcessResult? = state.withLock { s in
        guard s.leaderExited, s.readerFinished else { return nil }
        guard case .exited(let exitCode) = s.lifecycle else { return nil }
        return TerminalProcessResult(
          exitCode: exitCode,
          output: s.buffer.sanitizedString(),
          wasTruncated: s.buffer.wasTruncated,
          wasCancelled: s.wasCancelled,
          timedOut: false
        )
      }
      if let result {
        completionContinuation.yield(result)
        completionContinuation.finish()
      }
    }

    private func snapshotResult(exitCode: Int32) -> TerminalProcessResult {
      state.withLock { s in
        TerminalProcessResult(
          exitCode: exitCode,
          output: s.buffer.sanitizedString(),
          wasTruncated: s.buffer.wasTruncated,
          wasCancelled: s.wasCancelled,
          timedOut: false
        )
      }
    }
  }
#endif
