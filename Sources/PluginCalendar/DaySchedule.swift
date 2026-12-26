import Foundation

/// The events of one calendar day.
struct DaySchedule: Identifiable, Hashable, Sendable {
  static let daysPerWeek = 7

  /// Midnight at the start of the day.
  let date: Date
  /// All-day events first, then by start time.
  let events: [CalendarEvent]

  var id: Date { date }

  /// The seven days starting with the one that contains `date`.
  static func week(from date: Date, in calendar: Calendar) -> DateInterval {
    let start = calendar.startOfDay(for: date)
    return DateInterval(start: start, end: day(daysPerWeek, after: start, in: calendar))
  }

  /// Splits `events` into days. An event that spans several days appears on each of them.
  static func days(
    of events: [CalendarEvent],
    in week: DateInterval,
    calendar: Calendar
  ) -> [Self] {
    let sorted = events.sorted { order($0) < order($1) }
    return (0..<daysPerWeek).map { offset in
      let start = day(offset, after: week.start, in: calendar)
      let end = day(offset + 1, after: week.start, in: calendar)
      let events = sorted.filter { $0.start < end && ($0.end > start || $0.start >= start) }
      return Self(date: start, events: events)
    }
  }

  /// Goes through the calendar, because days that change to or from summer time are not 24 hours.
  static func day(_ offset: Int, after start: Date, in calendar: Calendar) -> Date {
    let day = calendar.date(byAdding: .day, value: offset, to: start)
    return day.map(calendar.startOfDay) ?? start + TimeInterval(offset) * 86_400
  }

  private static func order(_ event: CalendarEvent) -> (Int, Date, Date, String) {
    (event.isAllDay ? 0 : 1, event.start, event.end, event.id)
  }
}
