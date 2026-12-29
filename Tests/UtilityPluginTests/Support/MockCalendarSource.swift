import Foundation
import NotchTestSupport

@testable import PluginCalendar

/// Calendar database controlled by a test. It records everything the plugin asks of it.
@MainActor
final class MockCalendarSource: CalendarEventSource {
  var access: CalendarAccess {
    accessReads += 1
    return storedAccess
  }
  var storedAccess: CalendarAccess
  var answersPrompt: @MainActor () async throws -> Bool = { true }
  var snapshot = CalendarSnapshot()
  /// Runs while a snapshot is being read.
  var duringSnapshot: @MainActor () async -> Void = {}

  private(set) var accessReads = 0
  private(set) var prompts = 0
  private(set) var reads: [DateInterval] = []
  private(set) var syncs = 0
  private(set) var observers: [UUID: @MainActor () -> Void] = [:]

  init(access: CalendarAccess) {
    storedAccess = access
  }

  func requestAccess() async throws -> Bool {
    prompts += 1
    let isGranted = try await answersPrompt()
    storedAccess = isGranted ? .granted : .denied
    return isGranted
  }

  func snapshot(of interval: DateInterval, syncing: Bool) async -> CalendarSnapshot {
    reads.append(interval)
    syncs += syncing ? 1 : 0
    let result = snapshot
    await duringSnapshot()
    return result
  }

  func observeChanges(_ onChange: @escaping @MainActor () -> Void) async {
    let id = UUID()
    observers[id] = onChange
    let (stream, _) = AsyncStream.makeStream(of: Never.self)
    // Ends when the surrounding task is cancelled.
    for await _ in stream {}
    observers[id] = nil
  }

  func postChange() {
    for onChange in observers.values {
      onChange()
    }
  }
}

extension TestClock {
  func calendarEnvironment(
    opening open: @escaping @MainActor @Sendable (URL) -> Void = { _ in }
  ) -> CalendarEnvironment {
    CalendarEnvironment(
      calendar: .utc,
      now: { self.now },
      sleep: { try await self.sleep($0) },
      open: open
    )
  }
}

extension Calendar {
  static let utc = gregorian(in: "UTC")

  static func gregorian(in timeZone: String) -> Self {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZone) ?? .gmt
    return calendar
  }
}

extension CalendarEvent {
  /// An event described in minutes relative to the start of the test clock, midnight UTC.
  static func stub(
    _ title: String,
    from start: Double,
    to end: Double,
    joinable: Bool = true,
    calendar: String = "work",
    isAllDay: Bool = false,
    isDismissed: Bool = false
  ) -> Self {
    Self(
      seriesID: title,
      title: title,
      calendarID: calendar,
      start: Date(timeIntervalSinceReferenceDate: start * 60),
      end: Date(timeIntervalSinceReferenceDate: end * 60),
      isAllDay: isAllDay,
      isDismissed: isDismissed,
      link: joinable ? MeetingLinkParser.link(location: "https://whereby.com/\(title)") : nil
    )
  }
}
