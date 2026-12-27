#if os(macOS)
  import Darwin
  import Foundation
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
        guard pid > 0 else { return }
        // Ignore ESRCH if the process group has already exited.
        if kill(-pid, SIGKILL) != 0 && errno != ESRCH {
          _ = kill(pid, SIGKILL)
        }
      }
    }

    private let executablePath: String
    private let activeProcesses = Mutex<[UUID: ActiveProcess]>([:])

    init(executablePath: String = ProcessShortcutsRunner.defaultExecutablePath) {
      self.executablePath = executablePath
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
        let stderr = String(decoding: outcome.stderr, as: UTF8.self)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        throw ShortcutsListError.failed(exitCode: outcome.exitCode, stderr: stderr)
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
      let stderr = String(decoding: outcome.stderr, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return .failed(exitCode: outcome.exitCode, stderr: stderr)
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
      let result = await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Self.spawnAndWait(
              executablePath: path,
              arguments: arguments,
              handle: handle,
              maxBytes: Self.maxOutputBytes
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
      maxBytes: Int
    ) -> SpawnOutcome {
      if handle.wasCancelled {
        return SpawnOutcome(
          exitCode: -1, stdout: Data(), stderr: Data(), wasCancelled: true, binaryMissing: false)
      }
      guard FileManager.default.isExecutableFile(atPath: executablePath) else {
        return SpawnOutcome(
          exitCode: -1, stdout: Data(), stderr: Data(), wasCancelled: false, binaryMissing: true)
      }

      var stdoutPipe: [Int32] = [-1, -1]
      var stderrPipe: [Int32] = [-1, -1]
      guard pipe(&stdoutPipe) == 0 else {
        return SpawnOutcome(
          exitCode: -1, stdout: Data(), stderr: Data(), wasCancelled: false, binaryMissing: false)
      }
      guard pipe(&stderrPipe) == 0 else {
        close(stdoutPipe[0])
        close(stdoutPipe[1])
        return SpawnOutcome(
          exitCode: -1, stdout: Data(), stderr: Data(), wasCancelled: false, binaryMissing: false)
      }

      let devNull = open("/dev/null", O_RDONLY | O_CLOEXEC)
      _ = fcntl(stdoutPipe[0], F_SETFD, FD_CLOEXEC)
      _ = fcntl(stdoutPipe[1], F_SETFD, FD_CLOEXEC)
      _ = fcntl(stderrPipe[0], F_SETFD, FD_CLOEXEC)
      _ = fcntl(stderrPipe[1], F_SETFD, FD_CLOEXEC)

      var fileActions: posix_spawn_file_actions_t?
      posix_spawn_file_actions_init(&fileActions)
      defer { posix_spawn_file_actions_destroy(&fileActions) }

      if devNull >= 0 {
        posix_spawn_file_actions_adddup2(&fileActions, devNull, STDIN_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, devNull)
      }
      posix_spawn_file_actions_adddup2(&fileActions, stdoutPipe[1], STDOUT_FILENO)
      posix_spawn_file_actions_adddup2(&fileActions, stderrPipe[1], STDERR_FILENO)
      posix_spawn_file_actions_addclose(&fileActions, stdoutPipe[0])
      posix_spawn_file_actions_addclose(&fileActions, stdoutPipe[1])
      posix_spawn_file_actions_addclose(&fileActions, stderrPipe[0])
      posix_spawn_file_actions_addclose(&fileActions, stderrPipe[1])

      var spawnAttr: posix_spawnattr_t?
      posix_spawnattr_init(&spawnAttr)
      defer { posix_spawnattr_destroy(&spawnAttr) }
      // Put the child in its own process group (pgroup = 0 -> pgid == child pid) and avoid
      // inheriting unrelated parent descriptors from concurrent spawns.
      posix_spawnattr_setflags(
        &spawnAttr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
      posix_spawnattr_setpgroup(&spawnAttr, 0)

      let argvStrings = [executablePath] + arguments
      let cArgs: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
      defer {
        for ptr in cArgs {
          if let ptr { free(ptr) }
        }
      }

      var envStrings: [String] = ["LC_ALL=C.UTF-8"]
      let processEnv = ProcessInfo.processInfo.environment
      for key in ["HOME", "PATH", "USER", "TMPDIR", "LANG"] {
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

      // Close parent's copies of child pipe ends and /dev/null.
      if devNull >= 0 { close(devNull) }
      close(stdoutPipe[1])
      close(stderrPipe[1])

      guard spawnStatus == 0, pid > 0 else {
        close(stdoutPipe[0])
        close(stderrPipe[0])
        handle.markReaped()
        return SpawnOutcome(
          exitCode: -1,
          stdout: Data(),
          stderr: Data(),
          wasCancelled: handle.wasCancelled,
          binaryMissing: spawnStatus == ENOENT
        )
      }

      handle.didSpawn(pid: pid)

      let stdoutReadFD = stdoutPipe[0]
      let stderrReadFD = stderrPipe[0]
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
      var siginfo = siginfo_t()
      while true {
        let peek = waitid(P_PID, id_t(pid), &siginfo, WEXITED | WNOWAIT)
        if peek == 0 || (peek == -1 && errno != EINTR) {
          break
        }
      }
      handle.markReaped()

      var waitStatus: Int32 = 0
      var waitResult: pid_t
      repeat {
        waitResult = waitpid(pid, &waitStatus, 0)
      } while waitResult == -1 && errno == EINTR

      group.wait()

      let exitCode: Int32
      if waitResult == pid {
        let exited = (waitStatus & 0x7F) == 0
        if exited {
          exitCode = (waitStatus >> 8) & 0xFF
        } else {
          exitCode = 128 + (waitStatus & 0x7F)
        }
      } else {
        exitCode = -1
      }

      return SpawnOutcome(
        exitCode: exitCode,
        stdout: stdoutBox.get(),
        stderr: stderrBox.get(),
        wasCancelled: handle.wasCancelled,
        binaryMissing: false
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
