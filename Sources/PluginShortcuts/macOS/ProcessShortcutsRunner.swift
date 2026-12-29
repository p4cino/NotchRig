#if os(macOS)
  import Darwin
  import Foundation
  import ProcessSpawn
  import Synchronization

  /// Runs `/usr/bin/shortcuts` directly via `posix_spawn` with `POSIX_SPAWN_SETPGROUP`
  /// so the child is guaranteed to lead its own process group (`pgroup = 0`).
  ///
  /// - Zero shell involvement: arguments are passed directly as an argv array.
  /// - Bounded capture (256 KiB per stream) with full drain-to-EOF so large outputs never deadlock.
  /// - Single `Mutex`-guarded state machine tracks all active `list` and `run` processes so
  ///   `cancelAll()` synchronously sends `SIGKILL` to every process group without PID reuse races.
  final class ProcessShortcutsRunner: ShortcutsRunner, Sendable {
    static let defaultExecutablePath = "/usr/bin/shortcuts"
    static let maxOutputBytes = 256 * 1024

    private struct SpawnOutcome: Sendable {
      let exitCode: Int32
      let stdout: Data
      let stderr: Data
      let wasCancelled: Bool
      let binaryMissing: Bool
      /// `errno` of a `waitid` failure that was not `EINTR`, when the wait could not be completed.
      var waitErrno: Int32?
    }

    private enum ProcessState {
      case starting
      case running(pid: pid_t)
      case reaped
    }

    private final class ActiveProcess: Sendable {
      private struct Inner {
        var state: ProcessState = .starting
        var cancelled = false
      }

      private let inner = Mutex(Inner())

      var wasCancelled: Bool {
        inner.withLock { $0.cancelled }
      }

      /// Records the spawned PID, or immediately kills its process group if cancellation raced
      /// with `posix_spawn`.
      func didSpawn(pid: pid_t) {
        let shouldKill: Bool = inner.withLock { state in
          state.state = .running(pid: pid)
          return state.cancelled
        }
        if shouldKill {
          Self.killProcessGroup(pid)
        }
      }

      func cancel() {
        inner.withLock { state in
          state.cancelled = true
          if case .running(let pid) = state.state {
            // Keep the lock across kill() so waitid(WNOWAIT) -> markReaped() cannot
            // race with OS PID reuse before the signal is delivered.
            Self.killProcessGroup(pid)
          }
        }
      }

      /// Kills the group without recording a user cancellation. Used when the wait itself failed,
      /// so the child cannot be observed and must not be left running unobserved.
      func abort() {
        inner.withLock { state in
          if case .running(let pid) = state.state {
            Self.killProcessGroup(pid)
          }
        }
      }

      /// The child is gone and its PID may already be reused (`waitid` said `ECHILD`): move to
      /// `.reaped` without the surviving-descendant kill that `markReaped()` performs.
      func markGone() {
        inner.withLock { $0.state = .reaped }
      }

      func markReaped() {
        inner.withLock { state in
          if state.cancelled, case .running(let pid) = state.state {
            // Ensure any surviving grandchild holding stdout/stderr open is terminated
            // before group.wait() runs.
            Self.killProcessGroup(pid)
          }
          state.state = .reaped
        }
      }

      private static func killProcessGroup(_ pid: pid_t) {
        ProcessGroupSpawn.signalGroup(pid, signal: SIGKILL)
      }
    }

    private let executablePath: String
    private let waitPeek: ShortcutsChildWait.PeekAttempt
    private let activeProcesses = Mutex<[UUID: ActiveProcess]>([:])

    init(
      executablePath: String = ProcessShortcutsRunner.defaultExecutablePath,
      waitPeek: @escaping ShortcutsChildWait.PeekAttempt = { ShortcutsChildWait.systemPeek($0) }
    ) {
      self.executablePath = executablePath
      self.waitPeek = waitPeek
    }

    func listShortcuts() async throws -> [String] {
      let outcome = try await run(arguments: ["list"])
      if outcome.wasCancelled {
        throw ShortcutsListError.cancelled
      }
      if outcome.binaryMissing {
        throw ShortcutsListError.binaryUnavailable
      }
      guard outcome.exitCode == 0 else {
        throw ShortcutsListError.failed(
          exitCode: outcome.exitCode, stderr: Self.failureDetail(outcome))
      }
      let stdout = String(decoding: outcome.stdout, as: UTF8.self)
      return ValidatedShortcutName.parseListOutput(stdout)
    }

    func runShortcut(named name: ValidatedShortcutName) async throws -> ShortcutsRunResult {
      let outcome = try await run(arguments: ["run", "--", name.value])
      if outcome.wasCancelled {
        return .cancelled
      }
      if outcome.binaryMissing {
        return .binaryUnavailable
      }
      if outcome.exitCode == 0 {
        let output = String(decoding: outcome.stdout, as: UTF8.self)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        return .succeeded(output: output)
      }
      return .failed(exitCode: outcome.exitCode, stderr: Self.failureDetail(outcome))
    }

    private static func failureDetail(_ outcome: SpawnOutcome) -> String {
      let stderr = String(decoding: outcome.stderr, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let waitErrno = outcome.waitErrno else { return stderr }
      // The wait failure is the root cause; whatever the dying shell printed (for example a
      // "Killed" job notice) is only context, so it never replaces the failure message.
      let failure = L10n.format("Could not wait for the shortcuts process (errno %d).", waitErrno)
      return stderr.isEmpty ? failure : "\(failure) \(stderr)"
    }

    func cancelAll() {
      let snapshot = activeProcesses.withLock { Array($0.values) }
      for entry in snapshot {
        entry.cancel()
      }
    }

    private func run(arguments: [String]) async throws -> SpawnOutcome {
      let id = UUID()
      let handle = ActiveProcess()
      activeProcesses.withLock { $0[id] = handle }

      let path = executablePath
      let peek = waitPeek
      let result = await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Self.spawnAndWait(
              executablePath: path,
              arguments: arguments,
              handle: handle,
              maxBytes: Self.maxOutputBytes,
              waitPeek: peek
            )
            continuation.resume(returning: outcome)
          }
        }
      } onCancel: {
        handle.cancel()
      }

      activeProcesses.withLock { $0[id] = nil }
      return result
    }

    private static func spawnAndWait(
      executablePath: String,
      arguments: [String],
      handle: ActiveProcess,
      maxBytes: Int,
      waitPeek: ShortcutsChildWait.PeekAttempt
    ) -> SpawnOutcome {
      if handle.wasCancelled {
        return SpawnOutcome(
          exitCode: -1, stdout: Data(), stderr: Data(), wasCancelled: true, binaryMissing: false)
      }
      guard FileManager.default.isExecutableFile(atPath: executablePath) else {
        return SpawnOutcome(
          exitCode: -1, stdout: Data(), stderr: Data(), wasCancelled: false, binaryMissing: true)
      }

      let stdoutPipe: PipePair
      let stderrPipe: PipePair
      do {
        stdoutPipe = try ProcessGroupSpawn.makePipe()
      } catch {
        return SpawnOutcome(
          exitCode: -1, stdout: Data(), stderr: Data(), wasCancelled: false, binaryMissing: false)
      }
      do {
        stderrPipe = try ProcessGroupSpawn.makePipe()
      } catch {
        stdoutPipe.closeBoth()
        return SpawnOutcome(
          exitCode: -1, stdout: Data(), stderr: Data(), wasCancelled: false, binaryMissing: false)
      }

      var envStrings: [String] = ["LC_ALL=C.UTF-8"]
      let processEnv = ProcessInfo.processInfo.environment
      for key in ["HOME", "PATH", "USER", "TMPDIR", "LANG"] {
        if let value = processEnv[key], !value.contains("\0") {
          envStrings.append("\(key)=\(value)")
        }
      }

      let pid: pid_t
      do {
        pid = try ProcessGroupSpawn.spawn(
          executablePath: executablePath,
          arguments: arguments,
          environment: envStrings,
          stdoutFD: stdoutPipe.writeFD,
          stderrFD: stderrPipe.writeFD,
          stdinDevNull: true,
          closeFDs: [stdoutPipe.readFD, stdoutPipe.writeFD, stderrPipe.readFD, stderrPipe.writeFD]
        )
      } catch ProcessSpawnError.spawnFailed(let errnoCode) {
        stdoutPipe.closeBoth()
        stderrPipe.closeBoth()
        handle.markReaped()
        return SpawnOutcome(
          exitCode: -1,
          stdout: Data(),
          stderr: Data(),
          wasCancelled: handle.wasCancelled,
          binaryMissing: errnoCode == ENOENT
        )
      } catch {
        stdoutPipe.closeBoth()
        stderrPipe.closeBoth()
        handle.markReaped()
        return SpawnOutcome(
          exitCode: -1,
          stdout: Data(),
          stderr: Data(),
          wasCancelled: handle.wasCancelled,
          binaryMissing: false
        )
      }

      // Close parent's copies of child pipe ends.
      stdoutPipe.closeWrite()
      stderrPipe.closeWrite()

      handle.didSpawn(pid: pid)

      let stdoutReadFD = stdoutPipe.readFD
      let stderrReadFD = stderrPipe.readFD
      let stdoutBox = DataCollector()
      let stderrBox = DataCollector()
      let group = DispatchGroup()

      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        let data = drainBounded(fd: stdoutReadFD, maxBytes: maxBytes)
        close(stdoutReadFD)
        stdoutBox.set(data)
        group.leave()
      }

      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        let data = drainBounded(fd: stderrReadFD, maxBytes: maxBytes)
        close(stderrReadFD)
        stderrBox.set(data)
        group.leave()
      }

      // Wait without reaping first so the PID cannot be reused while cancel() signals it.
      var waitErrno: Int32?
      switch ShortcutsChildWait.waitForExitWithoutReaping(pid: pid, peek: waitPeek) {
      case .exited:
        break
      case .childUnavailable:
        // ECHILD: the child was reaped elsewhere and its PID may be reused, so never signal it
        // (not from here, not from a concurrent cancel) and do not `waitpid` on it either.
        waitErrno = ECHILD
        handle.markGone()
      case .failed(let errnoValue):
        // The wait failed but the child may still be running, and the blocking `waitpid` below
        // would then sit on it. Kill its group (it is still ours: nothing has reaped it) so the
        // wait returns, and report the failure instead of pretending the shortcut ran.
        waitErrno = errnoValue
        handle.abort()
      }
      handle.markReaped()

      let reaped =
        waitErrno == ECHILD
        ? (reaped: pid_t(-1), status: Int32(0)) : ProcessGroupSpawn.reap(pid: pid)

      group.wait()

      let exitCode: Int32
      if reaped.reaped == pid && waitErrno == nil {
        exitCode = ProcessGroupSpawn.decodeExitCode(reaped.status)
      } else {
        exitCode = -1
      }

      return SpawnOutcome(
        exitCode: exitCode,
        stdout: stdoutBox.get(),
        stderr: stderrBox.get(),
        wasCancelled: handle.wasCancelled,
        binaryMissing: false,
        waitErrno: waitErrno
      )
    }

    /// Reads until EOF, retaining only the first `maxBytes` so a chatty subprocess can never
    /// fill the 64 KiB pipe buffer and deadlock.
    private static func drainBounded(fd: Int32, maxBytes: Int) -> Data {
      var captured = Data()
      captured.reserveCapacity(min(maxBytes, 4096))
      var buffer = [UInt8](repeating: 0, count: 8192)
      while true {
        let count = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
          guard let baseAddress = rawBuffer.baseAddress else { return -1 }
          return Darwin.read(fd, baseAddress, rawBuffer.count)
        }
        if count > 0 {
          let remaining = maxBytes - captured.count
          if remaining > 0 {
            captured.append(contentsOf: buffer.prefix(min(count, remaining)))
          }
        } else if count == 0 {
          break
        } else if errno != EINTR {
          break
        }
      }
      return captured
    }
  }

  private final class DataCollector: Sendable {
    private let storage = Mutex(Data())

    func set(_ data: Data) {
      storage.withLock { $0 = data }
    }

    func get() -> Data {
      storage.withLock { $0 }
    }
  }
#endif
