import Foundation
import Synchronization

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// Stops a running program together with everything it started.
///
/// `Foundation.Process` makes each child the leader of its own process group, so one signal to
/// the group also reaches the commands an agent is running.
final class ProcessTermination: Sendable {
  private struct Target {
    let pid: pid_t
    let isGroupLeader: Bool
  }

  private enum State {
    case launching
    case running(Target)
    /// The group has been signalled and will be killed after the grace period.
    case terminating(Target)
    case finished
  }

  private let gracePeriod: DispatchTimeInterval
  private let state = Mutex(State.launching)

  init(gracePeriod: DispatchTimeInterval) {
    self.gracePeriod = gracePeriod
  }

  /// Records the child process ID as soon as `Process.run()` succeeds.
  func didLaunch(pid: pid_t) {
    let target = Target(pid: pid, isGroupLeader: getpgid(pid) == pid)
    state.withLock { state in
      guard case .launching = state else { return }
      state = .running(target)
    }
  }

  /// Sends `SIGTERM` before returning, then `SIGKILL` if anything survives the grace period.
  ///
  /// Synchronous on purpose: when the app quits, no later code may get a chance to run. `SIGINT`
  /// would be gentler, but background jobs of a shell ignore it.
  func terminate() {
    let didSignal = state.withLock { state in
      guard case .running(let target) = state else { return false }
      Self.signal(SIGTERM, to: target)
      state = .terminating(target)
      return true
    }
    guard didSignal else { return }
    DispatchQueue.global().asyncAfter(deadline: .now() + gracePeriod) { self.killSurvivors() }
  }

  /// Call when the program has exited, so its process ID is never signalled after it is reused.
  func programDidExit() {
    state.withLock { state in
      // Descendants of a terminated program may still be shutting down. Their group keeps the
      // process ID reserved, so the pending `SIGKILL` stays safe.
      if case .terminating(let target) = state, target.isGroupLeader, kill(-target.pid, 0) == 0 {
        return
      }
      state = .finished
    }
  }

  private func killSurvivors() {
    state.withLock { state in
      guard case .terminating(let target) = state else { return }
      Self.signal(SIGKILL, to: target)
      state = .finished
    }
  }

  private static func signal(_ number: Int32, to target: Target) {
    _ = kill(target.isGroupLeader ? -target.pid : target.pid, number)
  }
}
