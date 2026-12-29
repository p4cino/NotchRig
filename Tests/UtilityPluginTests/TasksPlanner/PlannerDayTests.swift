import Foundation
import NotchTestSupport
import Testing

@testable import PluginTasksPlanner

struct PlannerDayTests {
  // MARK: Days

  @Test func dayKeyRoundTripsAndOrdersLikeTheDays() throws {
    let day = PlannerDay(2026, 3, 8)
    #expect(day.dayKey == 20_260_308)
    #expect(PlannerDay(dayKey: day.dayKey) == day)
    #expect(PlannerDay(dayKey: 0) == nil)
    #expect(PlannerDay(2026, 12, 31) < PlannerDay(2027, 1, 1))
    #expect(PlannerDay(2026, 2, 9) < PlannerDay(2026, 10, 1))
  }

  @Test func recognizesDaysThatDoNotExist() {
    let calendar = Calendar.planner()
    #expect(PlannerDay(2028, 2, 29).isValid(in: calendar))
    #expect(!PlannerDay(2026, 2, 29).isValid(in: calendar))
    #expect(!PlannerDay(2026, 4, 31).isValid(in: calendar))
    #expect(!PlannerDay(2026, 13, 1).isValid(in: calendar))
  }

  @Test func addingDaysCrossesMonthsAndYears() {
    let calendar = Calendar.planner()
    #expect(PlannerDay(2026, 12, 31).adding(days: 1, in: calendar) == PlannerDay(2027, 1, 1))
    #expect(PlannerDay(2026, 3, 1).adding(days: -1, in: calendar) == PlannerDay(2026, 2, 28))
    #expect(PlannerDay(2028, 2, 28).adding(days: 1, in: calendar) == PlannerDay(2028, 2, 29))
  }

  // MARK: First weekday

  @Test(arguments: [
    (1, PlannerDay(2026, 1, 11), PlannerDay(2026, 1, 17)),
    (2, PlannerDay(2026, 1, 12), PlannerDay(2026, 1, 18)),
    (7, PlannerDay(2026, 1, 10), PlannerDay(2026, 1, 16)),
  ])
  func weekStartsOnTheFirstWeekday(firstWeekday: Int, first: PlannerDay, last: PlannerDay) {
    let calendar = Calendar.planner(firstWeekday: firstWeekday)
    // Wednesday 14 January 2026.
    let week = PlannerWeek(containing: PlannerDay(2026, 1, 14), calendar: calendar)
    #expect(week.days.count == 7)
    #expect(week.days.first == first)
    #expect(week.days.last == last)
    #expect(week.contains(PlannerDay(2026, 1, 14)))
  }

  @Test func weekAcrossTheNewYearKeepsItsSevenDays() {
    // Monday 28 December 2026.
    let monday = PlannerWeek(
      containing: PlannerDay(2026, 12, 30), calendar: .planner(firstWeekday: 2))
    #expect(monday.days.first == PlannerDay(2026, 12, 28))
    #expect(monday.days.last == PlannerDay(2027, 1, 3))
    let sunday = PlannerWeek(
      containing: PlannerDay(2026, 12, 30), calendar: .planner(firstWeekday: 1))
    #expect(sunday.days.first == PlannerDay(2026, 12, 27))
    #expect(sunday.days.last == PlannerDay(2027, 1, 2))
  }

  @Test func shiftingByWeeksMovesBySevenDays() {
    let calendar = Calendar.planner(firstWeekday: 2)
    let week = PlannerWeek(containing: PlannerDay(2026, 1, 14), calendar: calendar)
    func shifted(_ weeks: Int) -> PlannerWeek {
      PlannerWeek(
        containing: week.days[0].adding(days: 7 * weeks, in: calendar), calendar: calendar)
    }
    #expect(shifted(1).days.first == PlannerDay(2026, 1, 19))
    #expect(shifted(-3).days.first == PlannerDay(2025, 12, 22))
    #expect(shifted(52).days.first == PlannerDay(2027, 1, 11))
    // Neighbouring weeks share a boundary: no moment is missing and none is counted twice.
    #expect(shifted(1).interval.start == week.interval.end)
  }

  // MARK: Daylight-saving time

  @Test func newYorkSpringForwardWeekHasADayOf23Hours() {
    let calendar = Calendar.planner("America/New_York", firstWeekday: 1)
    let week = PlannerWeek(containing: PlannerDay(2026, 3, 10), calendar: calendar)
    #expect(week.days.first == PlannerDay(2026, 3, 8))
    #expect(week.days.map(\.day) == [8, 9, 10, 11, 12, 13, 14])
    #expect(week.days[0].interval(in: calendar).duration == 23 * 3600)
    #expect(week.days[1].interval(in: calendar).duration == 24 * 3600)
    #expect(week.interval.duration == (7 * 24 - 1) * 3600)
    // No instant belongs to two days or to none.
    for pair in zip(week.days, week.days.dropFirst()) {
      #expect(pair.0.interval(in: calendar).end == pair.1.start(in: calendar))
    }
  }

  @Test func newYorkFallBackWeekHasADayOf25Hours() {
    let calendar = Calendar.planner("America/New_York", firstWeekday: 1)
    let week = PlannerWeek(containing: PlannerDay(2026, 11, 3), calendar: calendar)
    #expect(week.days[0] == PlannerDay(2026, 11, 1))
    #expect(week.days[0].interval(in: calendar).duration == 25 * 3600)
    #expect(week.interval.duration == (7 * 24 + 1) * 3600)
  }

  @Test func warsawSpringForwardOnASundayEndsTheMondayWeek() {
    let calendar = Calendar.planner("Europe/Warsaw", firstWeekday: 2)
    let week = PlannerWeek(containing: PlannerDay(2026, 3, 25), calendar: calendar)
    #expect(week.days.first == PlannerDay(2026, 3, 23))
    #expect(week.days.last == PlannerDay(2026, 3, 29))
    #expect(week.days[6].interval(in: calendar).duration == 23 * 3600)
    let next = PlannerWeek(containing: PlannerDay(2026, 3, 30), calendar: calendar)
    #expect(next.days.first == PlannerDay(2026, 3, 30))
    #expect(next.interval.start == week.interval.end)
  }

  @Test func lordHoweShiftsByHalfAnHour() {
    let calendar = Calendar.planner("Australia/Lord_Howe", firstWeekday: 1)
    #expect(PlannerDay(2026, 10, 4).interval(in: calendar).duration == 23.5 * 3600)
    #expect(PlannerDay(2026, 4, 5).interval(in: calendar).duration == 24.5 * 3600)
  }

  @Test func aDayThatStartsAfterMidnightStillContainsItsFirstMoment() {
    // Clocks in São Paulo went forward at midnight on 4 November 2018, so the day began at 01:00.
    let calendar = Calendar.planner("America/Sao_Paulo")
    let day = PlannerDay(2018, 11, 4)
    let start = day.start(in: calendar)
    #expect(calendar.component(.hour, from: start) == 1)
    #expect(PlannerDay(start, in: calendar) == day)
    #expect(PlannerDay(start - 1, in: calendar) == PlannerDay(2018, 11, 3))
    #expect(day.interval(in: calendar).duration == 23 * 3600)
    #expect(day.isValid(in: calendar))
  }

  // MARK: Time zones and calendars

  @Test func theSameInstantIsAnotherDayInAnotherZone() {
    let instant = Calendar.planner("UTC").moment(2026, 3, 8, 3)
    #expect(PlannerDay(instant, in: .planner("America/New_York")) == PlannerDay(2026, 3, 7))
    #expect(PlannerDay(instant, in: .planner("Asia/Tokyo")) == PlannerDay(2026, 3, 8))
  }

  @Test func aStoredDayDoesNotMoveWhenTheZoneChanges() {
    let day = PlannerDay(2026, 3, 8)
    let tokyo = Calendar.planner("Asia/Tokyo")
    let newYork = Calendar.planner("America/New_York")
    #expect(day.interval(in: tokyo).start != day.interval(in: newYork).start)
    #expect(PlannerDay(day.start(in: tokyo), in: tokyo) == day)
    #expect(PlannerDay(day.start(in: newYork), in: newYork) == day)
  }

  @Test func otherCalendarsAreNormalizedToGregorianKeepingTheUsersWeekRules() {
    var buddhist = Calendar(identifier: .buddhist)
    buddhist.timeZone = TimeZone(identifier: "Asia/Bangkok") ?? .gmt
    buddhist.firstWeekday = 2
    buddhist.minimumDaysInFirstWeek = 4
    let gregorian = PlannerEnvironment.gregorian(like: buddhist)
    #expect(gregorian.identifier == .gregorian)
    #expect(gregorian.timeZone == buddhist.timeZone)
    #expect(gregorian.firstWeekday == 2)
    #expect(gregorian.minimumDaysInFirstWeek == 4)

    // 2569 in the Buddhist calendar is 2026.
    let instant = Calendar.planner("Asia/Bangkok").moment(2026, 1, 14, 9)
    #expect(buddhist.component(.year, from: instant) == 2569)
    #expect(PlannerDay(instant, in: gregorian) == PlannerDay(2026, 1, 14))
  }

  // MARK: Events on a day

  private let calendar = Calendar.planner("UTC", firstWeekday: 2)

  private func events(_ events: [PlannerEvent], on day: PlannerDay) -> [String] {
    let week = PlannerWeek(containing: day, calendar: calendar)
    return week.events(events, on: day, calendar: calendar).map(\.title)
  }

  @Test func anEventThatEndsAtMidnightBelongsToTheDayItEnded() {
    let event = PlannerEvent.stub(
      "late", from: calendar.moment(2026, 1, 14, 22), to: calendar.moment(2026, 1, 15))
    #expect(events([event], on: PlannerDay(2026, 1, 14)) == ["late"])
    #expect(events([event], on: PlannerDay(2026, 1, 15)).isEmpty)
  }

  @Test func aMultiDayEventAppearsOnEachDay() {
    let event = PlannerEvent.stub(
      "trip", from: calendar.moment(2026, 1, 13, 9), to: calendar.moment(2026, 1, 15, 17))
    for day in 13...15 {
      #expect(events([event], on: PlannerDay(2026, 1, day)) == ["trip"])
    }
    #expect(events([event], on: PlannerDay(2026, 1, 12)).isEmpty)
    #expect(events([event], on: PlannerDay(2026, 1, 16)).isEmpty)
  }

  @Test func anAllDayEventFillsItsDayAndSortsFirst() {
    let allDay = PlannerEvent.stub(
      "holiday", from: calendar.moment(2026, 1, 14),
      to: calendar.moment(2026, 1, 14, 23, 59), isAllDay: true)
    let early = PlannerEvent.stub(
      "standup", from: calendar.moment(2026, 1, 14, 8), to: calendar.moment(2026, 1, 14, 9))
    #expect(events([early, allDay], on: PlannerDay(2026, 1, 14)) == ["holiday", "standup"])
    #expect(events([allDay], on: PlannerDay(2026, 1, 15)).isEmpty)
  }

  @Test func anEventAcrossTheDaylightSavingGapIsOnBothDays() {
    let newYork = Calendar.planner("America/New_York", firstWeekday: 1)
    let event = PlannerEvent.stub(
      "deploy", from: newYork.moment(2026, 3, 7, 23), to: newYork.moment(2026, 3, 8, 4))
    let week = PlannerWeek(containing: PlannerDay(2026, 3, 8), calendar: newYork)
    #expect(week.events([event], on: PlannerDay(2026, 3, 7), calendar: newYork).count == 1)
    #expect(week.events([event], on: PlannerDay(2026, 3, 8), calendar: newYork).count == 1)
    #expect(week.events([event], on: PlannerDay(2026, 3, 9), calendar: newYork).isEmpty)
  }

  @Test func untitledEventsGetAName() {
    #expect(PlannerEvent(id: "a", title: nil, start: .now, end: .now).title == "Untitled Event")
    #expect(PlannerEvent(id: "a", title: "", start: .now, end: .now).title == "Untitled Event")
  }
}
