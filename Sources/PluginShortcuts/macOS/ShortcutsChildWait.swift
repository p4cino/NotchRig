#if os(macOS)
  import Darwin
  import Foundation

  /// The non-reaping wait that `ProcessShortcutsRunner` performs before it reaps (`waitid` with
  /// `WNOWAIT`), with the system call injected so tests can script its failures.
  enum ShortcutsChildWait {
    enum PeekResult: Equatable {
      /// The child has exited and is still an unreaped zombie, so its PID cannot be reused yet.
      case exited
      /// `ECHILD`: the child is not ours to wait for any more (someone else reaped it, for
      /// example under `SIGCHLD = SIG_IGN`). Its PID may already belong to another process.
      case childUnavailable
      /// Any other failure (`EINVAL`, ...). The child may well still be running.
      case failed(errnoValue: Int32)
    }

    /// One `waitid(P_PID, pid, ..., WEXITED | WNOWAIT)`: its return value and the `errno` that
    /// belongs to a -1.
    typealias PeekAttempt = @Sendable (_ pid: pid_t) -> (result: Int32, errnoValue: Int32)

    static func systemPeek(_ pid: pid_t) -> (result: Int32, errnoValue: Int32) {
      var info = siginfo_t()
      let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT)
      return (result, result == 0 ? 0 : errno)
    }

    /// Retries only on `EINTR`. Every other error ends the wait and is reported to the caller,
    /// which decides what is safe to do (see `ProcessShortcutsRunner.spawnAndWait`).
    static func waitForExitWithoutReaping(
      pid: pid_t,
      peek: PeekAttempt = { systemPeek($0) }
    ) -> PeekResult {
      while true {
        let attempt = peek(pid)
        if attempt.result == 0 { return .exited }
        switch attempt.errnoValue {
        case EINTR: continue
        case ECHILD: return .childUnavailable
        default: return .failed(errnoValue: attempt.errnoValue)
        }
      }
    }
  }
#endif
