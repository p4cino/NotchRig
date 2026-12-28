import Foundation

/// Time and one sleep, so that tests move time by hand and nothing waits for real.
struct MeetingStatusClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  var calendar: @Sendable () -> Calendar
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    calendar: { Calendar.current },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}
