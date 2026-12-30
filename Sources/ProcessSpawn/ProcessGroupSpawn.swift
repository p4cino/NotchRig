import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Errors thrown while configuring pipes, working directories, or spawning a child process.
public enum ProcessSpawnError: Error, Equatable, Sendable {
  case pipeFailed(errnoCode: Int32)
  case chdirFailed(errnoCode: Int32)
  case spawnFailed(errnoCode: Int32)
}

/// An owned POSIX pipe pair (`readFD`, `writeFD`).
public struct PipePair: Sendable, Equatable {
  public let readFD: Int32
  public let writeFD: Int32

  public init(readFD: Int32, writeFD: Int32) {
    self.readFD = readFD
    self.writeFD = writeFD
  }

  public func closeRead() {
    ProcessGroupSpawn.closeFD(readFD)
  }

  public func closeWrite() {
    ProcessGroupSpawn.closeFD(writeFD)
  }

  public func closeBoth() {
    closeRead()
    closeWrite()
  }
}

/// Signal mask and default-disposition reset policy applied to a spawned child.
public struct SignalReset: Sendable, Equatable {
  public let resetMask: Bool
  public let defaultSignals: [Int32]
  public let fillDefaultSignals: Bool

  /// Clears the blocked signal mask and restores default dispositions for all signals.
  public static let all = SignalReset(
    resetMask: true,
    defaultSignals: [],
    fillDefaultSignals: true
  )

  public init(
    resetMask: Bool = true,
    defaultSignals: [Int32] = [],
    fillDefaultSignals: Bool = false
  ) {
    self.resetMask = resetMask
    self.defaultSignals = defaultSignals
    self.fillDefaultSignals = fillDefaultSignals
  }
}

/// Result of a non-reaping `waitid(P_PID, ..., WEXITED | WNOWAIT)` call.
public enum ChildWaitPeek: Equatable, Sendable {
  /// The child has exited and is still an unreaped zombie, so its PID cannot be reused yet.
  case exited
  /// `ECHILD`: the child is no longer ours to wait for; its PID may belong to another process.
  case childUnavailable
  /// Any other error (`EINVAL`, etc.). The child may still be running.
  case failed(errnoValue: Int32)
}

/// Safe `strdup`-backed C string array builder for `posix_spawn` `argv`/`envp`.
public enum CStringArray {
  /// Duplicates `strings` into a `nil`-terminated array of C strings for the duration of `body`
  /// and frees every allocated buffer before returning.
  public static func withPointers<R>(
    _ strings: [String],
    _ body: ([UnsafeMutablePointer<CChar>?]) throws -> R
  ) rethrows -> R {
    let pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) } + [nil]
    defer {
      for ptr in pointers {
        if let ptr { free(ptr) }
      }
    }
    return try body(pointers)
  }
}

/// Shared hardened `posix_spawn` helper with process-group isolation and safe reaping.
///
/// - Always isolates the child in its own process group (`POSIX_SPAWN_SETPGROUP`, `pgroup = 0`).
/// - Sets `POSIX_SPAWN_CLOEXEC_DEFAULT` on Darwin so unrelated parent descriptors never leak.
/// - Zero shell involvement: `executablePath` and `arguments` are passed directly as `argv`.
/// - Callers perform any pre-spawn security checks (`realpath`, `O_NOFOLLOW`, `fstat`, SHA-256)
///   strictly before invoking `spawn(...)`.
public enum ProcessGroupSpawn {
  // MARK: - Pipe & FD helpers

  /// Creates a POSIX pipe and marks both ends `FD_CLOEXEC` by default.
  public static func makePipe(closeOnExec: Bool = true) throws -> PipePair {
    var fds: [Int32] = [-1, -1]
    guard pipe(&fds) == 0 else {
      throw ProcessSpawnError.pipeFailed(errnoCode: errno)
    }
    if closeOnExec {
      setCloseOnExec(fds[0])
      setCloseOnExec(fds[1])
    }
    return PipePair(readFD: fds[0], writeFD: fds[1])
  }

  /// Sets `FD_CLOEXEC` on `fd`, preserving any existing descriptor flags.
  public static func setCloseOnExec(_ fd: Int32) {
    let current = fcntl(fd, F_GETFD)
    if current >= 0 {
      _ = fcntl(fd, F_SETFD, current | FD_CLOEXEC)
    }
  }

  /// Sets `O_NONBLOCK` on `fd`, preserving any existing status flags.
  public static func setNonBlocking(_ fd: Int32) {
    let current = fcntl(fd, F_GETFL)
    if current >= 0 {
      _ = fcntl(fd, F_SETFL, current | O_NONBLOCK)
    }
  }

  /// Disables `SIGPIPE` delivery on writes to `fd` on Darwin (no-op on Linux).
  public static func setNoSigPipe(_ fd: Int32) {
    #if canImport(Darwin)
      _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    #endif
  }

  /// Moves `fd` above `STDERR_FILENO` via `F_DUPFD_CLOEXEC` if it collided with stdin/stdout/stderr.
  public static func moveAboveStdStreams(_ fd: Int32) -> Int32 {
    guard fd <= STDERR_FILENO else { return fd }
    let moved = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
    guard moved >= 0 else { return fd }
    close(fd)
    return moved
  }

  /// Closes `fd` if non-negative.
  public static func closeFD(_ fd: Int32) {
    if fd >= 0 {
      close(fd)
    }
  }

  // MARK: - Spawning

  /// Spawns `executablePath` directly via `posix_spawn` in its own process group (`pgroup = 0`).
  public static func spawn(
    executablePath: String,
    arguments: [String],
    environment: [String],
    workingDirectory: String? = nil,
    stdinFD: Int32? = nil,
    stdoutFD: Int32? = nil,
    stderrFD: Int32? = nil,
    stdinDevNull: Bool = false,
    stdoutDevNull: Bool = false,
    stderrDevNull: Bool = false,
    closeFDs: [Int32] = [],
    resetSignals: SignalReset? = nil
  ) throws -> pid_t {
    var fileActions: SpawnFileActions = makeFileActions()
    posix_spawn_file_actions_init(&fileActions)
    defer { posix_spawn_file_actions_destroy(&fileActions) }

    if let workingDirectory {
      let chdirStatus = workingDirectory.withCString { cwd in
        addChdir(&fileActions, cwd)
      }
      guard chdirStatus == 0 else {
        throw ProcessSpawnError.chdirFailed(errnoCode: chdirStatus)
      }
    }

    if stdinDevNull {
      posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    } else if let stdinFD {
      posix_spawn_file_actions_adddup2(&fileActions, stdinFD, STDIN_FILENO)
    }

    if stdoutDevNull {
      posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
    } else if let stdoutFD {
      posix_spawn_file_actions_adddup2(&fileActions, stdoutFD, STDOUT_FILENO)
    }

    if stderrDevNull {
      posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
    } else if let stderrFD {
      posix_spawn_file_actions_adddup2(&fileActions, stderrFD, STDERR_FILENO)
    }

    for fd in closeFDs where fd >= 0 {
      posix_spawn_file_actions_addclose(&fileActions, fd)
    }

    var spawnAttr: SpawnAttributes = makeSpawnAttr()
    posix_spawnattr_init(&spawnAttr)
    defer { posix_spawnattr_destroy(&spawnAttr) }

    #if canImport(Darwin)
      var flags: Int16 = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
    #else
      var flags: Int16 = Int16(POSIX_SPAWN_SETPGROUP)
    #endif

    if let resetSignals {
      if resetSignals.resetMask {
        flags |= Int16(POSIX_SPAWN_SETSIGMASK)
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        posix_spawnattr_setsigmask(&spawnAttr, &emptyMask)
      }
      if resetSignals.fillDefaultSignals || !resetSignals.defaultSignals.isEmpty {
        flags |= Int16(POSIX_SPAWN_SETSIGDEF)
        var defaultSet = sigset_t()
        if resetSignals.fillDefaultSignals {
          sigfillset(&defaultSet)
        } else {
          sigemptyset(&defaultSet)
          for sig in resetSignals.defaultSignals {
            sigaddset(&defaultSet, sig)
          }
        }
        posix_spawnattr_setsigdefault(&spawnAttr, &defaultSet)
      }
    }

    posix_spawnattr_setflags(&spawnAttr, flags)
    posix_spawnattr_setpgroup(&spawnAttr, 0)

    let argvStrings = [executablePath] + arguments
    var pid: pid_t = 0
    let spawnStatus: Int32 = CStringArray.withPointers(argvStrings) { cArgs in
      CStringArray.withPointers(environment) { cEnv in
        executablePath.withCString { pathPtr in
          posix_spawn(&pid, pathPtr, &fileActions, &spawnAttr, cArgs, cEnv)
        }
      }
    }

    guard spawnStatus == 0, pid > 0 else {
      throw ProcessSpawnError.spawnFailed(errnoCode: spawnStatus)
    }
    return pid
  }

  // MARK: - Signaling & reaping

  /// Signals the child's entire process group (`-pid`). Falls back to signaling `pid` directly
  /// only for `SIGKILL` when the group kill fails with an error other than `ESRCH`.
  public static func signalGroup(_ pid: pid_t, signal: Int32) {
    guard pid > 1 else { return }
    if kill(-pid, signal) != 0 && errno != ESRCH && signal == SIGKILL {
      _ = kill(pid, signal)
    }
  }

  /// Waits without reaping (`waitid(WEXITED | WNOWAIT)`), retrying only on `EINTR`.
  public static func waitForExitWithoutReaping(pid: pid_t) -> ChildWaitPeek {
    var siginfo = siginfo_t()
    while true {
      siginfo = siginfo_t()
      let result = waitid(P_PID, id_t(pid), &siginfo, WEXITED | WNOWAIT)
      if result == 0 {
        return .exited
      }
      switch errno {
      case EINTR:
        continue
      case ECHILD:
        return .childUnavailable
      default:
        return .failed(errnoValue: errno)
      }
    }
  }

  /// Reaps `pid` via `waitpid(pid, &status, 0)`, retrying only on `EINTR`.
  public static func reap(pid: pid_t) -> (reaped: pid_t, status: Int32) {
    var status: Int32 = 0
    var result: pid_t = -1
    repeat {
      result = waitpid(pid, &status, 0)
    } while result == -1 && errno == EINTR
    return (result, status)
  }

  /// Decodes a POSIX `waitpid` status into an exit code (`128 + signal` when terminated by signal).
  public static func decodeExitCode(_ status: Int32) -> Int32 {
    let signal = status & 0x7F
    if signal == 0 {
      return (status >> 8) & 0xFF
    }
    return 128 + signal
  }

  /// Waits for `pid` to exit without reaping (`WNOWAIT`), unconditionally kills its process group
  /// while the zombie still reserves `pid` (preventing PID-reuse races and orphaned grandchildren),
  /// then reaps via `waitpid` and returns the decoded exit code (or `-1` on failure, never `0`).
  public static func waitForExitAndKillGroup(pid: pid_t) -> Int32 {
    let peek = waitForExitWithoutReaping(pid: pid)
    guard peek != .childUnavailable else {
      return -1
    }
    signalGroup(pid, signal: SIGKILL)
    let result = reap(pid: pid)
    guard peek == .exited, result.reaped == pid else {
      return -1
    }
    return decodeExitCode(result.status)
  }

  /// Non-blocking check for `pid` exit using `waitid(WEXITED | WNOWAIT | WNOHANG)`.
  ///
  /// Returns `nil` if the child is still running, the decoded exit code after killing its process
  /// group and reaping it if it has exited, or `-1` on unexpected wait/reap error.
  public static func tryWaitNoHang(pid: pid_t) -> Int32? {
    var siginfo = siginfo_t()
    while true {
      siginfo = siginfo_t()
      let result = waitid(P_PID, id_t(pid), &siginfo, WEXITED | WNOWAIT | WNOHANG)
      if result == 0 {
        if hasNoChildEvent(siginfo) {
          return nil
        }
        signalGroup(pid, signal: SIGKILL)
        let reaped = reap(pid: pid)
        guard reaped.reaped == pid else {
          return -1
        }
        return decodeExitCode(reaped.status)
      }
      if errno == EINTR {
        continue
      }
      return -1
    }
  }

  // MARK: - Platform shims

  // Darwin declares these handles as optional pointers; glibc declares plain structs, so an
  // `Optional` of them cannot be passed to `posix_spawn*` there.
  #if canImport(Darwin)
    private typealias SpawnFileActions = posix_spawn_file_actions_t?
    private typealias SpawnAttributes = posix_spawnattr_t?
  #else
    private typealias SpawnFileActions = posix_spawn_file_actions_t
    private typealias SpawnAttributes = posix_spawnattr_t
  #endif

  /// `true` when a `waitid(..., WNOHANG)` call found no child with a state change. Swift cannot
  /// import glibc's `si_pid` (a macro over a union member), but `si_signo` stays zero in that case.
  private static func hasNoChildEvent(_ info: siginfo_t) -> Bool {
    #if canImport(Darwin)
      return info.si_pid == 0
    #else
      return info.si_signo == 0
    #endif
  }

  private static func makeFileActions() -> SpawnFileActions {
    #if canImport(Darwin)
      return nil
    #else
      return posix_spawn_file_actions_t()
    #endif
  }

  private static func makeSpawnAttr() -> SpawnAttributes {
    #if canImport(Darwin)
      return nil
    #else
      return posix_spawnattr_t()
    #endif
  }

  private static func addChdir(
    _ fileActions: inout SpawnFileActions,
    _ path: UnsafePointer<CChar>
  ) -> Int32 {
    #if canImport(Darwin)
      return posix_spawn_file_actions_addchdir(&fileActions, path)
    #else
      return posix_spawn_file_actions_addchdir_np(&fileActions, path)
    #endif
  }
}
