import Foundation

@testable import PluginTimers

/// Manually advanced clock that makes timer tests deterministic and instant.
@MainActor
final class TestClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now = Date(timeIntervalSinceReferenceDate: 0)
  private var sleepers: [UUID: Sleeper] = [:]

  /// Number of tasks currently waiting on the clock.
  var sleeperCount: Int { sleepers.count }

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
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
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
