import Foundation

/// System services the calendar depends on, replaceable in tests.
struct CalendarEnvironment: Sendable {
  var calendar: Calendar
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void
  var open: @MainActor @Sendable (URL) -> Void
}
