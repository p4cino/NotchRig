#if os(macOS)
  import Darwin
  import Foundation
  import Synchronization

  /// macOS process runner backed by `posix_spawn`.
  ///
  /// - Guarantees the child leads its own process group (`POSIX_SPAWN_SETPGROUP`, `pgroup = 0`).
  /// - Resets blocked signals (`POSIX_SPAWN_SETSIGMASK`) and default dispositions
  ///   (`POSIX_SPAWN_SETSIGDEF`) so tools like `yes | head` receive `SIGPIPE` normally.
  /// - Uses `POSIX_SPAWN_CLOEXEC_DEFAULT` and explicit `FD_CLOEXEC` + `O_NONBLOCK` on pipe fds.
  /// - Reads combined stdout/stderr on a dedicated thread via `poll()` with a wake pipe.
  /// - Uses `waitid(WEXITED | WNOWAIT)` to send any final group `SIGKILL` and transition `Mutex`
  ///   lifecycle state to `.reaping` **before** calling `waitpid`, eliminating PID-reuse races.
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
      /// Leader has exited (`WNOWAIT`) and is being reaped by `waitpid`; never signal again.
      case reaping
      case exited(exitCode: Int32)
    }

    private struct MutableState: Sendable {
      var lifecycle: Lifecycle
      var buffer = TerminalOutputBuffer()
      var wasCancelled = false
      var immediateKillRequested = false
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
      var wakeReadFD = wakePipe[0]
      var wakeWriteFD = wakePipe[1]

      // Ensure parent descriptors never leak into unrelated child processes.
      setCloseOnExec(readFD)
      setCloseOnExec(writeFD)
      setCloseOnExec(wakeReadFD)
      setCloseOnExec(wakeWriteFD)

      // Move all descriptors above STDERR_FILENO in case fds 0..2 were closed by LaunchServices.
      readFD = moveAboveStdStreams(readFD)
      writeFD = moveAboveStdStreams(writeFD)
      wakeReadFD = moveAboveStdStreams(wakeReadFD)
      wakeWriteFD = moveAboveStdStreams(wakeWriteFD)

      // Non-blocking reads guarantee wake/drain paths can never hang the reader thread.
      setNonBlocking(readFD)
      setNonBlocking(wakeReadFD)
      // Never kill the host process with SIGPIPE if the reader closes wakeReadFD before wakeReader().
      _ = fcntl(wakeWriteFD, F_SETNOSIGPIPE, 1)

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
      let chdirStatus = spec.workingDirectory.withCString { cwd in
        posix_spawn_file_actions_addchdir(&fileActions, cwd)
      }
      guard chdirStatus == 0 else {
        close(readFD)
        close(writeFD)
        close(wakeReadFD)
        close(wakeWriteFD)
        throw TerminalLaunchError.spawnFailed(errnoCode: chdirStatus)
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
          s.immediateKillRequested = true
          s.lifecycle = .terminating(pid: pid, isImmediateKill: true)
          Self.signalGroup(SIGKILL, pid: pid)
          return true
        case .reaping, .exited:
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
          s.immediateKillRequested = true
          Self.signalGroup(SIGKILL, pid: pid)
          return true
        }
        if didKill {
          handle.wakeReader()
        }
      }
    }

    private nonisolated static func signalGroup(_ sig: Int32, pid: pid_t) {
      guard pid > 1 else { return }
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

    private nonisolated static func setNonBlocking(_ fd: Int32) {
      let current = fcntl(fd, F_GETFL)
      if current >= 0 {
        _ = fcntl(fd, F_SETFL, current | O_NONBLOCK)
      }
    }

    private nonisolated static func moveAboveStdStreams(_ fd: Int32) -> Int32 {
      guard fd <= STDERR_FILENO else { return fd }
      let moved = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
      guard moved >= 0 else { return fd }
      close(fd)
      return moved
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
            let rawCopy = handle.state.withLock { s in
              (s.buffer, s.buffer.wasTruncated)
            }
            handle.snapshotContinuation.yield(
              TerminalOutputSnapshot(
                output: rawCopy.0.sanitizedString(),
                wasTruncated: rawCopy.1
              ))
            continue
          }
          // Leader exited and drain window elapsed; stop waiting on orphaned pipe holders.
          break
        }

        if (fds[0].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
          let readOutcome = drainAvailable(fd: readFD, into: &buffer, handle: handle)
          if readOutcome.receivedBytes, let handle {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if lastEmitTime == 0 || nowNs &- lastEmitTime >= emitIntervalNs {
              lastEmitTime = nowNs
              hasPendingSnapshot = false
              let rawCopy = handle.state.withLock { s in
                (s.buffer, s.buffer.wasTruncated)
              }
              handle.snapshotContinuation.yield(
                TerminalOutputSnapshot(
                  output: rawCopy.0.sanitizedString(),
                  wasTruncated: rawCopy.1
                ))
            } else {
              hasPendingSnapshot = true
            }
          }
          if readOutcome.reachedEOF {
            break
          }
          if !readOutcome.receivedBytes && (fds[0].revents & Int16(POLLHUP | POLLERR)) != 0 {
            break
          }
        }

        if (fds[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
          drainWakePipe(fd: wakeReadFD)
          guard let handle else { break }
          let immediateKill = handle.state.withLock { $0.immediateKillRequested }
          if immediateKill {
            _ = drainAvailable(fd: readFD, into: &buffer, handle: handle)
            break
          }
          // Normal leader exit: loop back so poll() applies the 250 ms short-drain timeout.
          continue
        }
      }

      guard let handle else { return }
      let rawFinal = handle.state.withLock { s -> (TerminalOutputBuffer, Bool) in
        s.readerFinished = true
        return (s.buffer, s.buffer.wasTruncated)
      }
      handle.snapshotContinuation.yield(
        TerminalOutputSnapshot(
          output: rawFinal.0.sanitizedString(),
          wasTruncated: rawFinal.1
        ))
      handle.snapshotContinuation.finish()
      handle.finishIfReady()
    }

    private struct DrainOutcome {
      var receivedBytes = false
      var reachedEOF = false
    }

    private nonisolated static func drainAvailable(
      fd: Int32,
      into buffer: inout [UInt8],
      handle: MacTerminalProcessHandle?
    ) -> DrainOutcome {
      var outcome = DrainOutcome()
      while true {
        let count = buffer.withUnsafeMutableBytes { raw in
          read(fd, raw.baseAddress, raw.count)
        }
        if count > 0 {
          outcome.receivedBytes = true
          if let handle {
            let chunk = Data(buffer[..<count])
            handle.state.withLock { $0.buffer.append(chunk) }
          }
          continue
        }
        if count == 0 {
          outcome.reachedEOF = true
          break
        }
        if errno == EINTR {
          continue
        }
        // EAGAIN / EWOULDBLOCK or unexpected error: stop draining for this poll cycle.
        if errno != EAGAIN && errno != EWOULDBLOCK {
          outcome.reachedEOF = true
        }
        break
      }
      return outcome
    }

    private nonisolated static func drainWakePipe(fd: Int32) {
      var scratch = [UInt8](repeating: 0, count: 64)
      while true {
        let count = scratch.withUnsafeMutableBytes { raw in
          read(fd, raw.baseAddress, raw.count)
        }
        if count > 0 { continue }
        if count < 0 && errno == EINTR { continue }
        break
      }
    }

    private nonisolated static func waitLoop(pid: pid_t, handle: MacTerminalProcessHandle?) {
      // Wait WITHOUT reaping first (WNOWAIT) so our Mutex prevents PID-reuse races.
      var siginfo = siginfo_t()
      var waitIDStatus: Int32 = -1
      while true {
        waitIDStatus = waitid(P_PID, id_t(pid), &siginfo, WEXITED | WNOWAIT)
        if waitIDStatus == 0 { break }
        if errno == EINTR { continue }
        break
      }

      guard let handle else {
        if waitIDStatus == 0 {
          var status: Int32 = 0
          _ = waitpid(pid, &status, 0)
        }
        return
      }

      if waitIDStatus != 0 {
        // Leader could not be waited with WNOWAIT (e.g. ECHILD): never signal pid again.
        handle.state.withLock { s in
          s.lifecycle = .exited(exitCode: -1)
          s.leaderExited = true
        }
        handle.wakeReader()
        handle.finishIfReady()
        return
      }

      // While the unreaped zombie still reserves `pid`, kill any surviving descendants in a
      // terminated group and transition to `.reaping` so no concurrent caller can signal a
      // reused PID after `waitpid` returns.
      handle.state.withLock { s in
        if case .terminating = s.lifecycle {
          signalGroup(SIGKILL, pid: pid)
        }
        s.lifecycle = .reaping
      }

      var status: Int32 = 0
      while true {
        let reaped = waitpid(pid, &status, 0)
        if reaped == pid || (reaped < 0 && errno != EINTR) { break }
      }
      let exitCode = decodeExitCode(status)

      handle.state.withLock { s in
        s.lifecycle = .exited(exitCode: exitCode)
        s.leaderExited = true
      }
      handle.wakeReader()
      handle.finishIfReady()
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
      let rawResult: (Int32, TerminalOutputBuffer, Bool, Bool)? = state.withLock { s in
        guard s.leaderExited, s.readerFinished else { return nil }
        guard case .exited(let exitCode) = s.lifecycle else { return nil }
        return (exitCode, s.buffer, s.buffer.wasTruncated, s.wasCancelled)
      }
      if let rawResult {
        completionContinuation.yield(
          TerminalProcessResult(
            exitCode: rawResult.0,
            output: rawResult.1.sanitizedString(),
            wasTruncated: rawResult.2,
            wasCancelled: rawResult.3,
            timedOut: false
          ))
        completionContinuation.finish()
      }
    }

    private func snapshotResult(exitCode: Int32) -> TerminalProcessResult {
      let raw = state.withLock { s in
        (s.buffer, s.buffer.wasTruncated, s.wasCancelled)
      }
      return TerminalProcessResult(
        exitCode: exitCode,
        output: raw.0.sanitizedString(),
        wasTruncated: raw.1,
        wasCancelled: raw.2,
        timedOut: false
      )
    }
  }
#endif
