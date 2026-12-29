import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginTasksPlanner

@MainActor
final class Counter {
  var value = 0
}

/// Calendar events (read-only context) and the clock the week follows.
@MainActor
struct TasksPlannerCalendarTests {
  private func event(_ title: String, _ calendar: Calendar, _ day: Int, _ hour: Int) -> PlannerEvent
  {
    .stub(
      title, from: calendar.moment(2026, 1, day, hour), to: calendar.moment(2026, 1, day, hour + 1)
    )
  }

  // MARK: Access

  @Test func withoutConnectingThePlannerWorksWithTasksAlone() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    let model = try await fixture.appear()
    let id = try model.addTask(title: "task", on: model.today)
    try model.schedule(id, on: PlannerDay(2026, 1, 16))
    try model.addNote(text: "note")
    model.showNextWeek()
    await settle()

    #expect(!model.isCalendarConnected)
    #expect(model.events.isEmpty)
    // Not even the authorization is read before the user connects.
    #expect(!fixture.source.touched)
  }

  @Test func accessGrantedForAnotherFeatureIsNotUsedUntilTheUserConnects() async throws {
    let fixture = PlannerFixture(access: .granted, connected: false)
    fixture.source.stored = [event("standup", fixture.clock.calendar, 14, 9)]
    let model = try await fixture.appear()
    #expect(!fixture.source.touched)
    #expect(model.events.isEmpty)

    model.connectCalendar()
    await settle()
    #expect(fixture.source.prompts == 0)
    #expect(model.isCalendarConnected)
    #expect(model.events.map(\.title) == ["standup"])
    #expect(fixture.source.observers.count == 1)
  }

  @Test func theConnectionIsRememberedAcrossRestartsOfThePlugin() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    fixture.source.stored = [event("standup", fixture.clock.calendar, 14, 9)]
    let first = try await fixture.appear()
    first.connectCalendar()
    await settle()
    #expect(fixture.source.prompts == 1)

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let second = try fixture.model()
    #expect(second.isCalendarConnected)
    second.plannerDidAppear()
    await settle()
    // The planner reads again without another press or another prompt.
    #expect(fixture.source.prompts == 1)
    #expect(second.events.map(\.title) == ["standup"])
  }

  @Test func refusingDoesNotCountAsConnecting() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    fixture.source.answersPrompt = { false }
    let model = try await fixture.appear()
    model.connectCalendar()
    await settle()
    #expect(!model.isCalendarConnected)
    #expect(model.access == .denied)
  }

  @Test func connectingPromptsOnceAndLoadsTheWeek() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    let calendar = fixture.clock.calendar
    fixture.source.stored = [
      event("standup", calendar, 14, 9),
      event("dentist", calendar, 16, 15),
      event("next week", calendar, 21, 9),
    ]
    let model = try await fixture.appear()

    model.connectCalendar()
    model.connectCalendar()
    await settle()

    #expect(fixture.source.prompts == 1)
    #expect(model.access == .granted)
    #expect(fixture.source.reads == [model.week.interval])
    #expect(fixture.source.observers.count == 1)
    #expect(model.events(on: PlannerDay(2026, 1, 14)).map(\.title) == ["standup"])
    #expect(model.events(on: PlannerDay(2026, 1, 16)).map(\.title) == ["dentist"])
    #expect(model.events(on: PlannerDay(2026, 1, 15)).isEmpty)
  }

  @Test func eventsAreReadOnlyContextNextToTheTasks() async throws {
    let fixture = PlannerFixture(access: .granted)
    let calendar = fixture.clock.calendar
    fixture.source.stored = [event("standup", calendar, 14, 9)]
    let model = try await fixture.appear()
    try model.addTask(title: "task", on: PlannerDay(2026, 1, 14))

    let events = model.events
    let reads = fixture.source.reads.count
    #expect(model.events(on: PlannerDay(2026, 1, 14)).map(\.title) == ["standup"])
    #expect(model.board.tasks(on: PlannerDay(2026, 1, 14)).map(\.title) == ["task"])

    // Working with tasks leaves the events exactly as they were, and reads nothing.
    let id = try #require(model.tasks.first?.id)
    try model.schedule(id, on: PlannerDay(2026, 1, 15))
    try model.setDone(id, true)
    try model.deleteTask(id)
    #expect(model.events == events)
    #expect(fixture.source.reads.count == reads)
    #expect(fixture.source.prompts == 0)
    #expect(model.tasks.isEmpty)
  }

  @Test func anAlreadyGrantedAccessLoadsWithoutAPrompt() async throws {
    let fixture = PlannerFixture(access: .granted)
    let model = try await fixture.appear()
    #expect(model.access == .granted)
    #expect(fixture.source.prompts == 0)
    #expect(fixture.source.reads.count == 1)
    #expect(fixture.source.observers.count == 1)
  }

  @Test func refusingKeepsThePlannerWorkingAndLeadsToSystemSettingsNextTime() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    fixture.source.answersPrompt = { false }
    let model = try await fixture.appear()

    model.connectCalendar()
    await settle()
    #expect(model.access == .denied)
    #expect(fixture.source.observers.isEmpty)
    #expect(fixture.source.reads.isEmpty)
    try model.addTask(title: "still works")
    #expect(model.tasks.count == 1)
    #expect(fixture.opened.isEmpty)

    model.connectCalendar()
    await settle()
    #expect(fixture.source.prompts == 1)
    #expect(fixture.opened.count == 1)
    #expect(fixture.opened.first?.scheme == "x-apple.systempreferences")
  }

  @Test func accessThatWasDeniedBeforeNeverPrompts() async throws {
    let fixture = PlannerFixture(access: .denied)
    let model = try await fixture.appear()
    #expect(!fixture.source.touched)
    model.connectCalendar()
    await settle()
    #expect(model.access == .denied)
    #expect(fixture.source.prompts == 0)
    #expect(fixture.opened.count == 1)
    #expect(fixture.source.reads.isEmpty)
  }

  @Test func aFailedPromptCanBeRepeated() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    fixture.source.answersPrompt = { throw CocoaError(.userCancelled) }
    let model = try await fixture.appear()
    model.connectCalendar()
    await settle()
    #expect(model.access == .undetermined)

    fixture.source.answersPrompt = { true }
    model.connectCalendar()
    await settle()
    #expect(model.access == .granted)
    #expect(fixture.source.prompts == 2)
  }

  @Test func switchingOffDuringThePromptDiscardsTheGrant() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    fixture.source.stored = [event("secret", fixture.clock.calendar, 14, 9)]
    let model = try await fixture.appear()
    fixture.source.answersPrompt = { [hub = fixture.hub, id = fixture.id] in
      hub.plugins.setEnabled(false, for: id)
      return true
    }

    model.connectCalendar()
    await settle()
    #expect(fixture.plugin == nil)
    #expect(model.access != .granted)
    #expect(model.events.isEmpty)
    #expect(fixture.source.reads.isEmpty)
    #expect(fixture.source.observers.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func accessTakenAwayInSystemSettingsStopsTheReading() async throws {
    let fixture = PlannerFixture(access: .granted)
    fixture.source.stored = [event("standup", fixture.clock.calendar, 14, 9)]
    let model = try await fixture.appear()
    #expect(model.events.count == 1)

    fixture.source.storedAccess = .denied
    model.plannerDidAppear()
    await settle()
    #expect(model.access == .denied)
    #expect(model.events.isEmpty)
    #expect(fixture.source.observers.isEmpty)
  }

  // MARK: Loading

  @Test func navigatingLoadsTheOtherWeekAndDropsTheOldOnesAnswer() async throws {
    let fixture = PlannerFixture(access: .granted)
    let calendar = fixture.clock.calendar
    let fired = Counter()
    fixture.source.stored = [event("old week", calendar, 14, 9)]
    let model = try await fixture.appear()
    #expect(model.events.map(\.title) == ["old week"])

    // While this week is being read the user moves to the next one, whose read answers
    // differently. The first read finishes last, with the old answer, and must be ignored.
    fixture.source.duringRead = { [source = fixture.source] in
      guard fired.value == 0 else { return }
      fired.value += 1
      source.stored = [event("next week", calendar, 21, 9)]
      model.showNextWeek()
    }
    model.showThisWeek()
    await settle()
    #expect(model.week.days.first == PlannerDay(2026, 1, 19))
    #expect(model.events.map(\.title) == ["next week"])
    #expect(fixture.source.reads.last == model.week.interval)
  }

  @Test func leavingThePlannerDuringALoadDiscardsTheResult() async throws {
    let fixture = PlannerFixture(access: .granted)
    fixture.source.stored = [event("standup", fixture.clock.calendar, 14, 9)]
    let model = try await fixture.appear()
    fixture.source.duringRead = { model.plannerDidDisappear() }
    model.showNextWeek()
    await settle()
    #expect(model.events.isEmpty)
  }

  @Test func aBurstOfCalendarChangesBecomesOneRead() async throws {
    let fixture = PlannerFixture(access: .granted)
    let model = try await fixture.appear()
    #expect(fixture.source.reads.count == 1)

    for _ in 0..<5 {
      fixture.source.postChange()
    }
    await settle()
    await fixture.clock.advance(by: 0.4)
    #expect(fixture.source.reads.count == 1)
    await fixture.clock.advance(by: 0.2)
    #expect(fixture.source.reads.count == 2)
    #expect(model.access == .granted)
  }

  // MARK: Clock

  @Test func midnightMovesTodayAndTurnsOpenTasksOverdue() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    let id = try model.addTask(title: "today's", on: PlannerDay(2026, 1, 14))
    #expect(model.today == PlannerDay(2026, 1, 14))
    #expect(model.board.overdue.isEmpty)
    #expect(fixture.clock.slept.count == 1)
    #expect(near(fixture.clock.slept.first, 12 * 3600))

    await fixture.clock.advance(by: 12 * 3600)
    #expect(model.today == PlannerDay(2026, 1, 15))
    #expect(model.board.overdue.map(\.id) == [id])
    // One sleeping task, always re-armed for the next midnight.
    #expect(fixture.clock.sleeperCount == 1)
    #expect(near(fixture.clock.slept.last, 24 * 3600))
  }

  @Test func theWeekMovesOnAtTheEndOfItsLastDay() async throws {
    let calendar = Calendar.planner(firstWeekday: 2)
    let fixture = PlannerFixture(now: calendar.moment(2026, 1, 18, 23, 30), access: .granted)
    let model = try await fixture.appear()
    #expect(model.week.days.first == PlannerDay(2026, 1, 12))
    #expect(fixture.source.reads.count == 1)

    await fixture.clock.advance(by: 30 * 60)
    #expect(model.today == PlannerDay(2026, 1, 19))
    #expect(model.week.days.first == PlannerDay(2026, 1, 19))
    #expect(fixture.source.reads.count == 2)
    #expect(fixture.source.reads.last == model.week.interval)
  }

  @Test func aWeekThatIsNotThisOneStaysWhereTheUserPutItAtMidnight() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    model.showNextWeek()
    await fixture.clock.advance(by: 12 * 3600)
    #expect(model.today == PlannerDay(2026, 1, 15))
    #expect(model.week.days.first == PlannerDay(2026, 1, 19))
    #expect(model.weekOffset == 1)
  }

  @Test func settingTheClockForwardMovesTodayWithoutAnyCalendarAccess() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    let model = try await fixture.appear()

    fixture.clock.jump(to: fixture.clock.calendar.moment(2026, 1, 20, 9))
    await fixture.clock.fireTimeChange()
    #expect(model.today == PlannerDay(2026, 1, 20))
    #expect(model.week.days.first == PlannerDay(2026, 1, 19))
    // The day timer was re-armed for the new midnight.
    #expect(fixture.clock.sleeperCount == 1)
    #expect(near(fixture.clock.slept.last, 15 * 3600))
    #expect(fixture.source.reads.isEmpty)
    #expect(fixture.source.prompts == 0)
  }

  @Test func settingTheClockBackWorksToo() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    fixture.clock.jump(to: fixture.clock.calendar.moment(2026, 1, 3, 18))
    await fixture.clock.fireTimeChange()
    #expect(model.today == PlannerDay(2026, 1, 3))
    #expect(model.week.days.first == PlannerDay(2025, 12, 29))
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test func changingTheTimeZoneChangesTodayButNotScheduledDays() async throws {
    let utc = Calendar.planner("UTC")
    // 03:00 UTC on 8 March 2026: still the 7th in New York, already the 8th in Tokyo.
    let instant = utc.moment(2026, 3, 8, 3)
    let fixture = PlannerFixture(
      now: instant, calendar: .planner("America/New_York", firstWeekday: 2), access: .granted)
    fixture.source.stored = [
      .stub(
        "call", from: instant.addingTimeInterval(3600), to: instant.addingTimeInterval(7200))
    ]
    let model = try await fixture.appear()
    let id = try model.addTask(title: "planned", on: PlannerDay(2026, 3, 8))
    #expect(model.today == PlannerDay(2026, 3, 7))
    #expect(model.events(on: PlannerDay(2026, 3, 7)).map(\.title) == ["call"])
    let reads = fixture.source.reads.count

    fixture.clock.calendar = .planner("Asia/Tokyo", firstWeekday: 2)
    await fixture.clock.fireTimeChange()
    #expect(model.today == PlannerDay(2026, 3, 8))
    #expect(model.tasks.first { $0.id == id }?.scheduledDay == PlannerDay(2026, 3, 8))
    #expect(model.board.tasks(on: PlannerDay(2026, 3, 8)).map(\.id) == [id])
    // The events are read again, because the days they fall on moved.
    #expect(fixture.source.reads.count == reads + 1)
    #expect(model.events(on: PlannerDay(2026, 3, 8)).map(\.title) == ["call"])
    #expect(model.events(on: PlannerDay(2026, 3, 7)).isEmpty)
  }

  @Test func theFirstWeekdayFollowsTheUsersRegion() async throws {
    let fixture = PlannerFixture(calendar: .planner(firstWeekday: 2))
    let model = try await fixture.appear()
    #expect(model.week.days.first == PlannerDay(2026, 1, 12))

    fixture.clock.calendar = .planner(firstWeekday: 1)
    await fixture.clock.fireTimeChange()
    #expect(model.week.days.first == PlannerDay(2026, 1, 11))
    #expect(model.week.days.count == 7)
  }

  @Test func theWeekOfADaylightSavingChangeHasSevenDaysWithTheirEvents() async throws {
    let newYork = Calendar.planner("America/New_York", firstWeekday: 1)
    let fixture = PlannerFixture(
      now: newYork.moment(2026, 3, 8, 12), calendar: newYork, access: .granted)
    fixture.source.stored = [
      .stub("brunch", from: newYork.moment(2026, 3, 8, 10), to: newYork.moment(2026, 3, 8, 11)),
      .stub("late", from: newYork.moment(2026, 3, 7, 23), to: newYork.moment(2026, 3, 8, 1)),
    ]
    let model = try await fixture.appear()
    #expect(model.week.days.map(\.day) == [8, 9, 10, 11, 12, 13, 14])
    #expect(model.week.interval.duration == 167 * 3600)
    #expect(model.events(on: PlannerDay(2026, 3, 8)).map(\.title) == ["late", "brunch"])
    #expect(model.events(on: PlannerDay(2026, 3, 9)).isEmpty)
    // The clocks went forward at 02:00, before now, so midnight is 12 hours away.
    #expect(near(fixture.clock.slept.first, 12 * 3600))
  }
}
