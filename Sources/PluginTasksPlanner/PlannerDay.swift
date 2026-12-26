import Foundation

/// A calendar day with no time and no time zone: "Tuesday 12 January".
///
/// Tasks are scheduled on a day, never on an instant. A task planned for Tuesday therefore stays on
/// Tuesday when the Mac changes time zone or a daylight-saving change makes the day 23 or 25 hours
/// long. The components are always Gregorian (see `PlannerEnvironment.gregorian`), so the persisted
/// `dayKey` means the same thing whatever calendar the user's region prefers.
struct PlannerDay: Hashable, Comparable, Codable, Sendable {
  let year: Int
  let month: Int
  let day: Int

  init(year: Int, month: Int, day: Int) {
    self.year = year
    self.month = month
    self.day = day
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.dayKey < rhs.dayKey
  }

  /// `yyyymmdd`, the form in which a day is stored. Sorts like the days themselves.
  var dayKey: Int { year * 10_000 + month * 100 + day }

  init?(dayKey: Int) {
    guard dayKey > 0 else { return nil }
    self.init(year: dayKey / 10_000, month: dayKey / 100 % 100, day: dayKey % 100)
  }
}

extension PlannerDay {
  /// The day that contains `date` in `calendar`, which must be Gregorian.
  init(_ date: Date, in calendar: Calendar) {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    self.init(year: parts.year ?? 1, month: parts.month ?? 1, day: parts.day ?? 1)
  }

  /// The first moment of the day. A day can start after midnight where daylight-saving time
  /// begins at midnight.
  func start(in calendar: Calendar) -> Date {
    let parts = DateComponents(year: year, month: month, day: day)
    return calendar.startOfDay(for: calendar.date(from: parts) ?? .distantPast)
  }

  /// Whether the components name a real day, which `February 30` does not.
  func isValid(in calendar: Calendar) -> Bool {
    PlannerDay(start(in: calendar), in: calendar) == self
  }

  func adding(days: Int, in calendar: Calendar) -> PlannerDay {
    // Through the calendar, because the days of a daylight-saving change are not 24 hours.
    let moved = calendar.date(byAdding: .day, value: days, to: start(in: calendar))
    return moved.map { PlannerDay($0, in: calendar) } ?? self
  }

  /// The moments from the start of the day to the start of the next.
  func interval(in calendar: Calendar) -> DateInterval {
    let start = start(in: calendar)
    let end = adding(days: 1, in: calendar).start(in: calendar)
    return DateInterval(start: start, end: max(start, end))
  }
}

/// System services the planner depends on, replaceable in tests.
struct PlannerEnvironment: Sendable {
  /// The user's calendar. A closure, so a change of time zone or region is picked up.
  var calendar: @MainActor @Sendable () -> Calendar
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void
  /// Calls `onChange` whenever the clock, the time zone or the region may have changed, until the
  /// surrounding task is cancelled. Needs no permission.
  var observeTimeChanges:
    @MainActor @Sendable (_ onChange: @escaping @MainActor () -> Void) async -> Void
  var open: @MainActor @Sendable (URL) -> Void

  /// The calendar every computation uses: Gregorian, with the user's time zone and week rules.
  @MainActor var gregorian: Calendar { Self.gregorian(like: calendar()) }

  static func gregorian(like calendar: Calendar) -> Calendar {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    gregorian.firstWeekday = calendar.firstWeekday
    gregorian.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek
    gregorian.locale = calendar.locale
    return gregorian
  }
}

/// The seven days around a day, from the first weekday of the user's calendar.
struct PlannerWeek: Hashable, Sendable {
  static let dayCount = 7

  let days: [PlannerDay]
  /// From the start of the first day to the start of the day after the last.
  let interval: DateInterval

  init(containing day: PlannerDay, calendar: Calendar) {
    let start = day.start(in: calendar)
    let first =
      calendar.dateInterval(of: .weekOfYear, for: start)
      .map { PlannerDay($0.start, in: calendar) } ?? day
    days = (0..<Self.dayCount).map { first.adding(days: $0, in: calendar) }
    interval = DateInterval(
      start: first.start(in: calendar),
      end: days[Self.dayCount - 1].interval(in: calendar).end)
  }

  func shifted(byWeeks weeks: Int, calendar: Calendar) -> Self {
    Self(containing: days[0].adding(days: weeks * Self.dayCount, in: calendar), calendar: calendar)
  }

  func contains(_ day: PlannerDay) -> Bool {
    days.contains(day)
  }

  /// Splits `events` by day. An event that spans several days appears on each of them, and one
  /// that ends exactly at midnight stays on the day it ended.
  func events(_ events: [PlannerEvent], on day: PlannerDay, calendar: Calendar) -> [PlannerEvent] {
    let span = day.interval(in: calendar)
    return
      events
      .filter { $0.start < span.end && ($0.end > span.start || $0.start >= span.start) }
      .sorted { $0.order < $1.order }
  }
}
