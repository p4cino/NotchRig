import Foundation

/// The clock sampling runs on, replaceable in tests.
struct MonitorClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  /// Sleeps on the continuous clock with a tolerance of up to 20 % (at most 1 s), which lets the
  /// system coalesce the timer with other wake-ups.
  static let system = Self(
    now: { Date() },
    sleep: {
      try await Task.sleep(
        for: .seconds($0), tolerance: .seconds(min(1, $0 * 0.2)), clock: .continuous)
    }
  )
}
