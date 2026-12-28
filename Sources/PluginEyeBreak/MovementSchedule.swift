import Foundation

/// Pure calendar arithmetic for movement reminders: where the working window is and where the next
/// reminder may land. Every date is an absolute instant; all wall-clock reasoning goes through the
/// injected `Calendar`, so a different time zone or a DST change moves the window, never the math.
public enum MovementSchedule {
  /// The working window that begins on the calendar day of `date`, or `nil` when that weekday is
  /// not a working day.
  public static func window(
    onDayOf date: Date,
    hours: MovementWorkingHours,
    calendar: Calendar
  ) -> Range<Date>? {
    guard hours.weekdays.contains(calendar.component(.weekday, from: date)) else { return nil }
    let dayStart = calendar.startOfDay(for: date)
    guard
      let start = instant(minuteOfDay: hours.startMinute, dayStart: dayStart, calendar: calendar),
      let end = instant(minuteOfDay: hours.endMinute, dayStart: dayStart, calendar: calendar),
      start < end
    else { return nil }
    return start..<end
  }

  /// Whether reminders may be delivered at `date`. Always true when working hours are off.
  public static func isWithinWorkingHours(
    _ date: Date,
    hours: MovementWorkingHours,
    calendar: Calendar
  ) -> Bool {
    guard hours.isEnabled else { return true }
    return window(onDayOf: date, hours: hours, calendar: calendar)?.contains(date) ?? false
  }

  /// The first working window that starts after `date`, looking at most a week ahead.
  public static func nextWindow(
    after date: Date,
    hours: MovementWorkingHours,
    calendar: Calendar
  ) -> Range<Date>? {
    var day = calendar.startOfDay(for: date)
    for _ in 0...7 {
      if let window = window(onDayOf: day, hours: hours, calendar: calendar),
        window.lowerBound > date
      {
        return window
      }
      guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
      day = calendar.startOfDay(for: nextDay)
    }
    return nil
  }

  /// The instant a reminder that would like to fire at `candidate` actually fires.
  ///
  /// Inside the working window (or with working hours off) that is `candidate`. Outside it the
  /// reminder waits for the next window and counts one interval from its start, so the day never
  /// opens with an instant reminder; the result is kept inside that window.
  public static func nextReminder(
    candidate: Date,
    interval: TimeInterval,
    hours: MovementWorkingHours,
    calendar: Calendar
  ) -> Date {
    guard hours.isEnabled else { return candidate }
    if isWithinWorkingHours(candidate, hours: hours, calendar: calendar) { return candidate }
    guard let window = nextWindow(after: candidate, hours: hours, calendar: calendar) else {
      return candidate
    }
    return min(window.lowerBound.addingTimeInterval(interval), window.upperBound - 60)
  }

  private static func instant(minuteOfDay: Int, dayStart: Date, calendar: Calendar) -> Date? {
    if minuteOfDay >= MovementWorkingHours.minutesPerDay {
      return calendar.date(byAdding: .day, value: 1, to: dayStart).map(calendar.startOfDay(for:))
    }
    return calendar.date(
      bySettingHour: minuteOfDay / 60,
      minute: minuteOfDay % 60,
      second: 0,
      of: dayStart,
      matchingPolicy: .nextTime
    )
  }
}
