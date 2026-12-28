import Foundation

@testable import PluginTimers

/// Manually advanced clock that makes timer tests deterministic and instant.
@MainActor
final class TestClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct Waiter {
    let condition: @MainActor () -> Bool
    let continuation: CheckedContinuation<Bool, Never>
    let guardTask: Task<Void, Never>
  }

  private(set) var now = Date(timeIntervalSinceReferenceDate: 0)
  private var sleepers: [UUID: Sleeper] = [:]
  private var waiters: [UUID: Waiter] = [:]

  /// Number of tasks currently waiting on the clock.
  var sleeperCount: Int { sleepers.count }

  /// When each task that waits on the clock wants to wake, earliest first. A test that expects a
  /// task to be rescheduled compares this with the exact deadline, which an old sleeper that is
  /// still being cancelled cannot have.
  var pendingDeadlines: [Date] { sleepers.values.map(\.deadline).sorted() }

  /// How many sleeps have ever started, woken or cancelled ones included. A test that expects a
  /// task to sleep *again* compares it with the value from before, because the old sleeper may
  /// still be registered while its cancellation is on its way.
  private(set) var sleepsStarted = 0

  /// Suspends until `condition` holds. It is checked at once and again after every change of the
  /// sleepers (a sleep starts, is woken or is cancelled), so nothing is guessed with yields or
  /// sleeps. `false` means it still did not hold after `limit`: a guard that turns a broken run
  /// into a failure instead of a hang, never what a passing test waits for.
  func wait(
    until condition: @escaping @MainActor () -> Bool, limit: Duration = .seconds(60)
  ) async -> Bool {
    if condition() { return true }
    return await withCheckedContinuation { continuation in
      let id = UUID()
      let guardTask = Task { [weak self] in
        try? await Task.sleep(for: limit)
        self?.finishWaiter(id, result: false)
      }
      waiters[id] = Waiter(condition: condition, continuation: continuation, guardTask: guardTask)
    }
  }

  /// Suspends until exactly `count` tasks wait on the clock. See `wait(until:limit:)`.
  func waitForSleepers(_ count: Int) async -> Bool {
    await wait { [self] in sleeperCount == count }
  }

  private func finishWaiter(_ id: UUID, result: Bool) {
    guard let waiter = waiters.removeValue(forKey: id) else { return }
    waiter.guardTask.cancel()
    waiter.continuation.resume(returning: result)
  }

  private func sleepersChanged() {
    for (id, waiter) in waiters where waiter.condition() {
      finishWaiter(id, result: true)
    }
  }

  var timeSource: TimeSource {
    TimeSource(
      now: { self.now },
      sleep: { try await self.sleep($0) }
    )
  }

  func advance(by interval: TimeInterval) async {
    await settle()
    now += interval
    for (id, sleeper) in sleepers where sleeper.deadline <= now {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    sleepersChanged()
    await settle()
  }

  /// Moves the wall clock without waking anyone, as when the user changes the system time.
  func setBack(by interval: TimeInterval) {
    now -= interval
  }

  func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = now + interval
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation {
        sleepers[id] = Sleeper(deadline: deadline, continuation: $0)
        sleepsStarted += 1
        sleepersChanged()
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
        self.sleepersChanged()
      }
    }
  }
}

/// Lets every already scheduled main-actor job run.
@MainActor
func settle() async {
  for _ in 0..<20 {
    await Task.yield()
  }
  for _ in 0..<3 {
    // Yielding alone cannot wait for a job that hops through the thread pool, which other tests
    // running in parallel may keep busy.
    try? await Task.sleep(for: .milliseconds(1))
    for _ in 0..<20 {
      await Task.yield()
    }
  }
}
