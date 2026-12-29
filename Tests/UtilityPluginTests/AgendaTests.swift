import Foundation
import NotchTestSupport
import Testing

@testable import PluginCalendar

struct AgendaTests {
  private func agenda(_ events: [CalendarEvent], atMinute minute: Double) -> Agenda {
    Agenda(events: events, at: date(minute), leadTime: 600)
  }

  private func date(_ minute: Double) -> Date {
    Date(timeIntervalSinceReferenceDate: minute * 60)
  }

  @Test(arguments: [
    (0.0, false, false, 50.0),
    (49.9, false, false, 50.0),
    (50.0, true, false, 60.0),
    (59.9, true, false, 60.0),
    (60.0, false, true, 90.0),
    (89.9, false, true, 90.0),
  ])
  func followsMeetingThroughItsPhases(
    minute: Double, isImminent: Bool, isCurrent: Bool, next: Double
  ) {
    let agenda = agenda([.stub("sync", from: 60, to: 90)], atMinute: minute)
    #expect(agenda.isUpcomingImminent == isImminent)
    #expect((agenda.current != nil) == isCurrent)
    #expect((agenda.upcoming != nil) == !isCurrent)
    #expect(agenda.featured?.title == "sync")
    #expect(agenda.nextTransition == date(next))
  }

  @Test func isEmptyOnceEverythingIsOver() {
    let agenda = agenda([.stub("sync", from: 60, to: 90)], atMinute: 90)
    #expect(agenda.featured == nil)
    #expect(agenda.nextTransition == nil)
  }

  @Test func showsBothSidesOfBackToBackMeetings() {
    let events: [CalendarEvent] = [.stub("b", from: 60, to: 90), .stub("a", from: 30, to: 60)]

    let before = agenda(events, atMinute: 49)
    #expect(before.featured?.title == "a")
    let during = agenda(events, atMinute: 55)
    #expect(during.current?.title == "a")
    #expect(during.upcoming?.title == "b")
    #expect(during.featured?.title == "b")
    let after = agenda(events, atMinute: 60)
    #expect(after.current?.title == "b")
    #expect(after.upcoming == nil)
  }

  @Test func ignoresAllDayEvents() {
    let agenda = agenda([.stub("trip", from: 0, to: 1440, isAllDay: true)], atMinute: -5)
    #expect(agenda.featured == nil)
    #expect(agenda.nextTransition == nil)
  }

  @Test func onlyJoinableMeetingsStayAfterTheyStart() {
    let events: [CalendarEvent] = [.stub("lunch", from: 0, to: 60, joinable: false)]
    #expect(agenda(events, atMinute: -5).upcoming?.title == "lunch")
    #expect(agenda(events, atMinute: 5).current == nil)
  }

  @Test func joinSkipsEventsWithoutLink() {
    let agenda = agenda(
      [.stub("call", from: 70, to: 90), .stub("lunch", from: 60, to: 70, joinable: false)],
      atMinute: 0)
    #expect(agenda.upcoming?.title == "lunch")
    #expect(agenda.nextJoinable?.title == "call")
  }

  @Test func breaksTiesTowardsJoinableMeeting() {
    let events: [CalendarEvent] = [
      .stub("a", from: 60, to: 90, joinable: false), .stub("b", from: 60, to: 90),
    ]
    #expect(agenda(events, atMinute: 55).upcoming?.title == "b")
    #expect(agenda(events.reversed(), atMinute: 55).upcoming?.title == "b")
  }

  @Test func latestOfOverlappingMeetingsIsCurrent() {
    let agenda = agenda([.stub("a", from: 0, to: 60), .stub("b", from: 5, to: 20)], atMinute: 10)
    #expect(agenda.current?.title == "b")
  }
}

struct DayScheduleTests {
  private func titles(_ events: [CalendarEvent]) -> [[String]] {
    let week = DaySchedule.week(from: Date(timeIntervalSinceReferenceDate: 3600), in: .utc)
    return DaySchedule.days(of: events, in: week, calendar: .utc).map { $0.events.map(\.title) }
  }

  @Test func sortsAllDayEventsFirst() {
    let days = titles([
      .stub("late", from: 600, to: 660), .stub("early", from: 540, to: 600),
      .stub("holiday", from: 0, to: 1440, isAllDay: true),
    ])
    #expect(days == [["holiday", "early", "late"], [], [], [], [], [], []])
  }

  @Test func repeatsMultiDayEventsAndRespectsMidnight() {
    let days = titles([
      .stub("trip", from: -600, to: 1500), .stub("until midnight", from: 1380, to: 1440),
      .stub("instant", from: 1440, to: 1440),
    ])
    #expect(days[0] == ["trip", "until midnight"])
    #expect(days[1] == ["trip", "instant"])
    #expect(days[2].isEmpty)
  }

  @Test func keepsMidnightAcrossSummerTime() throws {
    let warsaw = Calendar.gregorian(in: "Europe/Warsaw")
    let friday = try #require(
      warsaw.date(from: DateComponents(year: 2026, month: 3, day: 27, hour: 15)))
    let week = DaySchedule.week(from: friday, in: warsaw)
    let days = DaySchedule.days(of: [], in: week, calendar: warsaw)

    #expect(days.map { warsaw.component(.hour, from: $0.date) } == Array(repeating: 0, count: 7))
    #expect(days.map { warsaw.component(.day, from: $0.date) } == [27, 28, 29, 30, 31, 1, 2])
    #expect(week.duration == 7 * 86_400 - 3600)
  }
}
