import Foundation

/// One occurrence of a calendar event, detached from the framework it came from.
struct CalendarEvent: Identifiable, Hashable, Sendable {
  /// Unique per occurrence, unlike the identifier that all repeats of an event share.
  let id: String
  let title: String
  let calendarID: CalendarInfo.ID
  let start: Date
  let end: Date
  let isAllDay: Bool
  /// The user declined the event or its organizer cancelled it.
  let isDismissed: Bool
  let link: MeetingLink?

  init(
    seriesID: String,
    title: String?,
    calendarID: CalendarInfo.ID,
    start: Date,
    end: Date,
    isAllDay: Bool = false,
    isDismissed: Bool = false,
    link: MeetingLink? = nil
  ) {
    id = "\(seriesID)@\(start.timeIntervalSinceReferenceDate)"
    self.title = title.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.string("Untitled Event")
    self.calendarID = calendarID
    self.start = start
    self.end = max(start, end)
    self.isAllDay = isAllDay
    self.isDismissed = isDismissed
    self.link = link
  }
}

/// A calendar the user can show or hide.
struct CalendarInfo: Identifiable, Hashable, Sendable {
  /// sRGB components in `0...1`.
  struct Color: Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
  }

  let id: String
  let title: String
  /// Account the calendar belongs to, such as "iCloud".
  let account: String
  let color: Color?
}

/// Everything read from the calendar database at one moment.
struct CalendarSnapshot: Hashable, Sendable {
  var calendars: [CalendarInfo] = []
  var events: [CalendarEvent] = []
}
