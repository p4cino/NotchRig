import Foundation
import Testing

@testable import PluginEyeBreak

enum MovementTestDates {
  static func calendar(_ identifier: String = "UTC") -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: identifier)!
    return calendar
  }

  static func date(
    _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0,
    in calendar: Calendar = calendar()
  ) -> Date {
    calendar.date(
      from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
  }

  /// 2026-12-28 is a Monday.
  static let monday10 = date(2026, 12, 28, 10, 0)
}

@Suite("Movement schedule")
struct MovementScheduleTests {
  private let utc = MovementTestDates.calendar()
  private let interval: TimeInterval = 45 * 60
  private var workday: MovementWorkingHours {
    MovementWorkingHours(isEnabled: true, startMinute: 9 * 60, endMinute: 17 * 60)
  }

  private func fire(
    _ candidate: Date, hours: MovementWorkingHours? = nil, calendar: Calendar? = nil
  ) -> Date {
    MovementSchedule.nextReminder(
      candidate: candidate, interval: interval, hours: hours ?? workday,
      calendar: calendar ?? utc)
  }

  @Test("Working hours off never move the reminder")
  func hoursOff() {
    let candidate = MovementTestDates.date(2026, 12, 27, 3, 0)  // Sunday night
    #expect(fire(candidate, hours: MovementWorkingHours()) == candidate)
  }

  @Test("Inside the window the candidate stands; the end is exclusive")
  func insideWindow() {
    let inside = MovementTestDates.date(2026, 12, 28, 16, 59)
    #expect(fire(inside) == inside)
    let atEnd = MovementTestDates.date(2026, 12, 28, 17, 0)
    #expect(fire(atEnd) == MovementTestDates.date(2026, 12, 29, 9, 45))
  }

  @Test("After the window the reminder waits for the next working day plus one interval")
  func afterWindow() {
    #expect(
      fire(MovementTestDates.date(2026, 12, 28, 17, 30))
        == MovementTestDates.date(2026, 12, 29, 9, 45))
  }

  @Test("Before the window the day starts counting at its opening time")
  func beforeWindow() {
    #expect(
      fire(MovementTestDates.date(2026, 12, 28, 7, 0))
        == MovementTestDates.date(2026, 12, 28, 9, 45))
  }

  @Test("Weekends are skipped when only Monday to Friday are working days")
  func weekendSkipped() {
    // Friday 2027-01-01 18:00 -> Monday 2027-01-04 09:45.
    #expect(
      fire(MovementTestDates.date(2027, 1, 1, 18, 0))
        == MovementTestDates.date(2027, 1, 4, 9, 45))
    let saturday = MovementTestDates.date(2027, 1, 2, 12, 0)
    #expect(!MovementSchedule.isWithinWorkingHours(saturday, hours: workday, calendar: utc))
    #expect(
      MovementSchedule.window(onDayOf: saturday, hours: workday, calendar: utc) == nil)
  }

  @Test("A window shorter than the interval still yields a date inside the window")
  func shortWindow() {
    let hours = MovementWorkingHours(isEnabled: true, startMinute: 9 * 60, endMinute: 9 * 60 + 20)
    let result = fire(MovementTestDates.date(2026, 12, 28, 18, 0), hours: hours)
    #expect(result == MovementTestDates.date(2026, 12, 29, 9, 19))
    #expect(MovementSchedule.isWithinWorkingHours(result, hours: hours, calendar: utc))
  }

  @Test("A window that ends at midnight covers the late evening")
  func endsAtMidnight() {
    let hours = MovementWorkingHours(
      isEnabled: true, startMinute: 9 * 60, endMinute: 1440, weekdays: Set(1...7))
    #expect(
      MovementSchedule.isWithinWorkingHours(
        MovementTestDates.date(2026, 12, 28, 23, 30), hours: hours, calendar: utc))
    #expect(
      !MovementSchedule.isWithinWorkingHours(
        MovementTestDates.date(2026, 12, 29, 0, 0), hours: hours, calendar: utc))
  }

  @Test("Spring-forward DST: Monday 09:00 local is 07:00Z after the clocks moved")
  func springForward() {
    let warsaw = MovementTestDates.calendar("Europe/Warsaw")
    // Saturday 2027-03-27 22:00 CET; clocks jump on Sunday 02:00.
    let candidate = MovementTestDates.date(2027, 3, 27, 22, 0, in: warsaw)
    let expected = MovementTestDates.date(2027, 3, 29, 9, 45, in: warsaw)
    #expect(fire(candidate, calendar: warsaw) == expected)
    #expect(expected == MovementTestDates.date(2027, 3, 29, 7, 45))  // 09:45 CEST = 07:45Z
  }

  @Test("Fall-back DST: Monday 09:00 local is 08:00Z after the clocks moved back")
  func fallBack() {
    let warsaw = MovementTestDates.calendar("Europe/Warsaw")
    let candidate = MovementTestDates.date(2027, 10, 30, 22, 0, in: warsaw)
    let expected = MovementTestDates.date(2027, 11, 1, 9, 45, in: warsaw)
    #expect(fire(candidate, calendar: warsaw) == expected)
    #expect(expected == MovementTestDates.date(2027, 11, 1, 8, 45))  // 09:45 CET = 08:45Z
  }

  @Test("On the day the clocks change, the window keeps its wall-clock edges")
  func windowOnDSTDay() throws {
    let warsaw = MovementTestDates.calendar("Europe/Warsaw")
    let hours = MovementWorkingHours(
      isEnabled: true, startMinute: 60, endMinute: 5 * 60, weekdays: Set(1...7))
    let sunday = MovementTestDates.date(2027, 3, 28, 12, 0, in: warsaw)
    let window = try #require(
      MovementSchedule.window(onDayOf: sunday, hours: hours, calendar: warsaw))
    #expect(window.lowerBound == MovementTestDates.date(2027, 3, 28, 0, 0))  // 01:00 CET
    #expect(window.upperBound == MovementTestDates.date(2027, 3, 28, 3, 0))  // 05:00 CEST
  }

  @Test("The same instant can be in or out of the window after a time zone change")
  func timeZoneChange() {
    let instant = MovementTestDates.date(2026, 12, 28, 15, 0)  // 15:00Z Monday
    let tokyo = MovementTestDates.calendar("Asia/Tokyo")  // 00:00 Tuesday
    #expect(MovementSchedule.isWithinWorkingHours(instant, hours: workday, calendar: utc))
    #expect(!MovementSchedule.isWithinWorkingHours(instant, hours: workday, calendar: tokyo))
    // In Tokyo the next opening is Tuesday 09:00 JST, i.e. 00:00Z, and the reminder is 00:45Z.
    #expect(fire(instant, calendar: tokyo) == MovementTestDates.date(2026, 12, 29, 0, 45))
  }

  @Test("No working weekday never loops forever")
  func noWindowFound() {
    var hours = workday
    hours.weekdays = []  // normalize() restores the default; bypass it to prove termination
    let candidate = MovementTestDates.date(2026, 12, 28, 20, 0)
    #expect(MovementSchedule.nextWindow(after: candidate, hours: hours, calendar: utc) == nil)
    #expect(fire(candidate, hours: hours) == candidate)
  }
}

@Suite("Movement configuration and rotation")
struct MovementConfigurationTests {
  @Test("Defaults: 45 minutes, every kind, working hours off")
  func defaults() {
    let configuration = MovementConfiguration()
    #expect(configuration.intervalMinutes == 45)
    #expect(configuration.kinds == Set(MovementKind.allCases))
    #expect(!configuration.workingHours.isEnabled)
  }

  @Test("The interval is clamped to 15...120")
  func intervalClamped() {
    var configuration = MovementConfiguration(intervalMinutes: 5)
    #expect(configuration.intervalMinutes == 15)
    configuration.intervalMinutes = 500
    #expect(configuration.intervalMinutes == 120)
    configuration.intervalMinutes = 60
    #expect(configuration.intervalMinutes == 60)
  }

  @Test("At least one kind and one weekday always remain, and the window stays valid")
  func invariants() {
    var configuration = MovementConfiguration()
    configuration.kinds = []
    #expect(configuration.kinds == Set(MovementKind.allCases))

    configuration.workingHours.weekdays = []
    #expect(configuration.workingHours.weekdays == MovementWorkingHours.defaultWeekdays)

    configuration.workingHours.startMinute = 20 * 60
    configuration.workingHours.endMinute = 8 * 60
    #expect(configuration.workingHours.startMinute == 20 * 60)
    #expect(configuration.workingHours.endMinute == 20 * 60 + 15)

    configuration.workingHours.startMinute = 5000
    #expect(configuration.workingHours.startMinute == 1440 - 15)
    #expect(configuration.workingHours.endMinute == 1440)
  }

  @Test("Settings round-trip and decode tolerantly")
  func codable() throws {
    let configuration = MovementConfiguration(
      intervalMinutes: 30,
      kinds: [.water, .walk],
      workingHours: MovementWorkingHours(
        isEnabled: true, startMinute: 8 * 60, endMinute: 16 * 60, weekdays: [2, 4]))
    let data = try JSONEncoder().encode(configuration)
    #expect(try JSONDecoder().decode(MovementConfiguration.self, from: data) == configuration)

    let empty = try JSONDecoder().decode(MovementConfiguration.self, from: Data("{}".utf8))
    #expect(empty == MovementConfiguration())
    let partial = try JSONDecoder().decode(
      MovementConfiguration.self, from: Data(#"{"intervalMinutes": 3}"#.utf8))
    #expect(partial.intervalMinutes == 15)
  }

  @Test("Rotation walks the enabled kinds in order, then changes the wording")
  func rotation() {
    var rotation = MovementRotation()
    let kinds: [MovementKind] = [.stand, .water]
    let first = rotation.next(kinds: kinds)
    let second = rotation.next(kinds: kinds)
    let third = rotation.next(kinds: kinds)
    let fourth = rotation.next(kinds: kinds)
    #expect(
      [first.kind, second.kind, third.kind, fourth.kind] == [.stand, .water, .stand, .water])
    #expect(first.text != third.text)
    #expect(second.text != fourth.text)
    #expect(rotation.shownCount == 4)
  }

  @Test("Every wording eventually repeats and every kind has wording")
  func wordings() {
    var rotation = MovementRotation()
    var seen: Set<String> = []
    for _ in 0..<(MovementKind.allCases.count * 3) {
      seen.insert(rotation.next(kinds: MovementKind.allCases).text)
    }
    #expect(seen.count == MovementKind.allCases.count * 3)
    let again = rotation.next(kinds: MovementKind.allCases)
    #expect(seen.contains(again.text))
    for kind in MovementKind.allCases {
      #expect(MovementRotation.variants[kind]?.isEmpty == false)
    }
  }

  @Test("An empty kind list falls back to all kinds")
  func emptyFallback() {
    var rotation = MovementRotation()
    #expect(rotation.next(kinds: []).kind == .stand)
  }
}
