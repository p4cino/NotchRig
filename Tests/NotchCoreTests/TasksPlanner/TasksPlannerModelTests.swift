import Foundation
import Testing

@testable import PluginTasksPlanner

/// Tasks and notes: what the user can do, and what is stored.
@MainActor
struct TasksPlannerModelTests {
  private let today = PlannerDay(2026, 1, 14)

  // MARK: Tasks

  @Test func addsRenamesCompletesAndDeletesATask() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()

    let id = try model.addTask(title: "  Buy milk \n")
    #expect(model.tasks.map(\.title) == ["Buy milk"])
    #expect(fixture.store.tasks[id]?.title == "Buy milk")
    #expect(model.tasks[0].createdAt == fixture.clock.now)
    #expect(model.board.inbox.map(\.id) == [id])

    try model.rename(id, to: "Buy oat milk")
    #expect(fixture.store.tasks[id]?.title == "Buy oat milk")

    try model.setDone(id, true)
    #expect(model.tasks[0].completedAt == fixture.clock.now)
    #expect(model.board.inbox.isEmpty)
    #expect(model.board.doneInbox.map(\.id) == [id])

    // Finishing again keeps the first time; reopening clears it.
    await fixture.clock.advance(by: 60)
    try model.setDone(id, true)
    #expect(fixture.store.tasks[id]?.completedAt == fixture.clock.now - 60)
    try model.setDone(id, false)
    #expect(fixture.store.tasks[id]?.completedAt == nil)
    #expect(model.board.inbox.map(\.id) == [id])

    try model.deleteTask(id)
    #expect(model.tasks.isEmpty)
    #expect(fixture.store.tasks.isEmpty)
  }

  @Test func newTasksGoToTheEndOfTheirBucket() async throws {
    let model = try await PlannerFixture().appear()
    try model.addTask(title: "a")
    try model.addTask(title: "b")
    try model.addTask(title: "c", on: today)
    try model.addTask(title: "d", on: today)
    #expect(model.board.inbox.map(\.title) == ["a", "b"])
    #expect(model.board.tasks(on: today).map(\.title) == ["c", "d"])
  }

  @Test func rejectsBadInputWithoutChangingAnything() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    let id = try model.addTask(title: "keep")

    #expect(throws: PlannerError.empty) { try model.addTask(title: "   ") }
    #expect(throws: PlannerError.tooLong) {
      try model.addTask(title: String(repeating: "x", count: 501))
    }
    #expect(throws: PlannerError.empty) { try model.rename(id, to: "") }
    #expect(throws: PlannerError.notFound) { try model.rename(UUID(), to: "x") }
    #expect(throws: PlannerError.notFound) { try model.setDone(UUID(), true) }
    #expect(throws: PlannerError.notFound) { try model.deleteTask(UUID()) }
    #expect(model.tasks.map(\.title) == ["keep"])
    #expect(fixture.store.tasks.count == 1)
  }

  @Test func refusesMoreItemsThanTheLimit() async throws {
    let full = (0..<PlannerLimits.itemCount).map { PlannerTask.stub("t\($0)") }
    let fixture = PlannerFixture(store: FakeTaskStore(tasks: full))
    let model = try await fixture.appear()
    #expect(model.tasks.count == PlannerLimits.itemCount)
    #expect(throws: PlannerError.limitReached) { try model.addTask(title: "one too many") }
    #expect(fixture.store.tasks.count == PlannerLimits.itemCount)
  }

  @Test func aFailedWriteLeavesTheStateAsItWas() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    let id = try model.addTask(title: "original")
    let before = model.tasks

    fixture.store.failsWrites = true
    #expect(throws: PlannerError.storageUnavailable) { try model.addTask(title: "new") }
    #expect(throws: PlannerError.storageUnavailable) { try model.rename(id, to: "renamed") }
    #expect(throws: PlannerError.storageUnavailable) { try model.setDone(id, true) }
    #expect(throws: PlannerError.storageUnavailable) { try model.schedule(id, on: today) }
    #expect(throws: PlannerError.storageUnavailable) { try model.deleteTask(id) }
    #expect(model.tasks == before)

    model.attempt { try model.rename(id, to: "renamed") }
    #expect(model.lastError == PlannerError.storageUnavailable.message)

    fixture.store.failsWrites = false
    model.attempt { try model.rename(id, to: "renamed") }
    #expect(model.lastError == nil)
    #expect(model.tasks.map(\.title) == ["renamed"])
  }

  @Test func clearsCompletedTasksOnly() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    let finished = try model.addTask(title: "finished", on: today)
    let open = try model.addTask(title: "open", on: today)
    try model.setDone(finished, true)

    try model.clearCompleted()
    #expect(model.tasks.map(\.id) == [open])
    #expect(Set(fixture.store.tasks.keys) == [open])
    // Nothing to clear is not an error.
    try model.clearCompleted()
  }

  // MARK: Scheduling

  @Test func schedulesToADayAndBackToTheInbox() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    let first = try model.addTask(title: "first", on: today)
    let id = try model.addTask(title: "task")

    try model.schedule(id, on: today)
    #expect(model.board.inbox.isEmpty)
    #expect(model.board.tasks(on: today).map(\.title) == ["first", "task"])
    #expect(fixture.store.tasks[id]?.scheduledDay == today)

    try model.schedule(id, on: nil)
    #expect(model.board.inbox.map(\.id) == [id])
    #expect(model.board.tasks(on: today).map(\.id) == [first])
    #expect(fixture.store.tasks[id]?.scheduledDay == nil)
  }

  @Test func reschedulesAcrossDaysAndWeeks() async throws {
    let model = try await PlannerFixture().appear()
    let id = try model.addTask(title: "task", on: PlannerDay(2026, 1, 14))
    let monday = PlannerDay(2026, 1, 12)
    let nextWeek = PlannerDay(2026, 1, 21)
    let nextMonth = PlannerDay(2026, 2, 3)
    #expect(model.week.contains(monday))
    #expect(!model.week.contains(nextWeek))

    for day in [monday, nextWeek, nextMonth, PlannerDay(2027, 1, 1)] {
      try model.schedule(id, on: day)
      #expect(model.tasks[0].scheduledDay == day)
      #expect(model.board.tasks(on: day).map(\.id) == [id])
    }
    #expect(model.board.tasks(on: PlannerDay(2026, 1, 14)).isEmpty)
  }

  @Test func theWeekShowsTheTasksOfItsDays() async throws {
    let model = try await PlannerFixture().appear()
    try model.addTask(title: "this week", on: PlannerDay(2026, 1, 16))
    try model.addTask(title: "next week", on: PlannerDay(2026, 1, 22))

    #expect(model.week.days.map { model.board.openCount(on: $0) } == [0, 0, 0, 0, 1, 0, 0])
    model.showNextWeek()
    #expect(model.week.days.first == PlannerDay(2026, 1, 19))
    #expect(model.week.days.map { model.board.openCount(on: $0) } == [0, 0, 0, 1, 0, 0, 0])
    model.showThisWeek()
    #expect(model.week.days.first == PlannerDay(2026, 1, 12))
  }

  @Test func aFinishedTaskKeepsItsDayWhenMoved() async throws {
    let model = try await PlannerFixture().appear()
    let id = try model.addTask(title: "task", on: today)
    try model.setDone(id, true)
    try model.schedule(id, on: PlannerDay(2026, 1, 15))
    #expect(model.tasks[0].isDone)
    #expect(model.board.tasks(on: PlannerDay(2026, 1, 15)).map(\.id) == [id])
    #expect(model.board.overdue.isEmpty)
  }

  @Test func schedulingToTheSameDayWritesNothing() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    let id = try model.addTask(title: "task", on: today)
    let saves = fixture.store.saves
    try model.schedule(id, on: today)
    #expect(fixture.store.saves == saves)
  }

  @Test func refusesUnknownTasksAndDaysThatDoNotExist() async throws {
    let model = try await PlannerFixture().appear()
    let id = try model.addTask(title: "task")
    #expect(throws: PlannerError.notFound) { try model.schedule(UUID(), on: today) }
    #expect(throws: PlannerError.notFound) { try model.schedule(id, on: PlannerDay(2026, 2, 30)) }
    #expect(model.tasks[0].scheduledDay == nil)
  }

  @Test func tasksFromEarlierDaysAreOverdueUntilMoved() async throws {
    let model = try await PlannerFixture().appear()
    let id = try model.addTask(title: "late", on: PlannerDay(2026, 1, 13))
    #expect(model.board.overdue.map(\.id) == [id])
    try model.schedule(id, on: model.today)
    #expect(model.board.overdue.isEmpty)
  }

  @Test func movesATaskToTheTopOfItsBucket() async throws {
    let model = try await PlannerFixture().appear()
    try model.addTask(title: "a")
    let b = try model.addTask(title: "b")
    try model.addTask(title: "c")
    try model.moveToTop(b)
    #expect(model.board.inbox.map(\.title) == ["b", "a", "c"])
    #expect(throws: PlannerError.notFound) { try model.moveToTop(UUID()) }
  }

  // MARK: Notes

  @Test func addsEditsAndDeletesNotes() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()

    let first = try model.addNote(text: "  call the plumber\n")
    await fixture.clock.advance(by: 60)
    let second = try model.addNote(text: "ideas:\n- one\n- two")
    #expect(fixture.store.notes[first]?.text == "call the plumber")
    #expect(fixture.store.notes[second]?.text == "ideas:\n- one\n- two")
    #expect(model.sortedNotes.map(\.id) == [second, first])

    await fixture.clock.advance(by: 60)
    try model.updateNote(first, text: "call the plumber at 9")
    #expect(fixture.store.notes[first]?.updatedAt == fixture.clock.now)
    #expect(fixture.store.notes[first]?.createdAt == fixture.clock.now - 120)
    #expect(model.sortedNotes.map(\.id) == [first, second])

    try model.deleteNote(second)
    #expect(model.notes.map(\.id) == [first])
    #expect(fixture.store.notes.keys.map { $0 } == [first])
  }

  @Test func rejectsBadNotesAndUnknownIdentifiers() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    let id = try model.addNote(text: "keep")
    let saves = fixture.store.saves

    #expect(throws: PlannerError.empty) { try model.addNote(text: " \n ") }
    #expect(throws: PlannerError.tooLong) {
      try model.addNote(text: String(repeating: "x", count: PlannerLimits.noteLength + 1))
    }
    #expect(throws: PlannerError.empty) { try model.updateNote(id, text: "") }
    #expect(throws: PlannerError.notFound) { try model.updateNote(UUID(), text: "x") }
    #expect(throws: PlannerError.notFound) { try model.deleteNote(UUID()) }
    // Saving the same text again is not an edit.
    try model.updateNote(id, text: "keep")
    #expect(fixture.store.saves == saves)
    #expect(model.notes.map(\.text) == ["keep"])
  }

  @Test func aFailedNoteWriteChangesNothing() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    let id = try model.addNote(text: "keep")
    fixture.store.failsWrites = true
    #expect(throws: PlannerError.storageUnavailable) { try model.addNote(text: "new") }
    #expect(throws: PlannerError.storageUnavailable) { try model.updateNote(id, text: "changed") }
    #expect(throws: PlannerError.storageUnavailable) { try model.deleteNote(id) }
    #expect(model.notes.map(\.text) == ["keep"])
  }

  // MARK: Loading and storage failures

  @Test func loadsWhatTheStoreHolds() async throws {
    let task = PlannerTask.stub("stored", day: today)
    let note = PlannerNote(
      id: UUID(), text: "stored note", createdAt: .distantPast, updatedAt: .distantPast)
    let model = try await PlannerFixture(store: FakeTaskStore(tasks: [task], notes: [note]))
      .appear()
    #expect(model.storage == .ready)
    #expect(model.tasks == [task])
    #expect(model.notes == [note])
  }

  @Test func aStoreThatWillNotOpenIsReportedAndCanBeRetried() async throws {
    let existing = PlannerTask.stub("precious")
    let fixture = PlannerFixture(store: FakeTaskStore(tasks: [existing]))
    fixture.storeOpenFails = true
    let model = try await fixture.appear()
    #expect(model.storage == .unavailable)
    #expect(model.tasks.isEmpty)
    #expect(throws: PlannerError.storageUnavailable) { try model.addTask(title: "lost") }

    // Nothing was deleted, and the next attempt works once the store opens.
    fixture.storeOpenFails = false
    model.retryStorage()
    #expect(model.storage == .ready)
    #expect(model.tasks == [existing])
    try model.addTask(title: "kept")
    #expect(fixture.store.tasks.count == 2)
  }

  @Test func aLoadThatFailsLeavesTheStoreAlone() async throws {
    let fixture = PlannerFixture(store: FakeTaskStore(tasks: [.stub("precious")]))
    fixture.store.failsLoads = true
    let model = try await fixture.appear()
    #expect(model.storage == .unavailable)
    #expect(fixture.store.tasks.count == 1)
    #expect(fixture.store.saves == 0)
  }

  @Test func addingAfterAnOpeningFailureOpensTheStoreAgain() async throws {
    let fixture = PlannerFixture()
    fixture.storeOpenFails = true
    let model = try await fixture.appear()
    fixture.storeOpenFails = false
    // The user fixed the problem, so a capture from elsewhere works without pressing Try Again.
    try model.addTask(title: "now it works")
    #expect(model.storage == .ready)
  }

  // MARK: Drag

  #if os(macOS)
    @Test func droppingTasksSchedulesThemAndIgnoresUnknownOnes() async throws {
      let model = try await PlannerFixture().appear()
      let id = try model.addTask(title: "task")

      #expect(model.drop([TaskDragItem(id: id)], on: PlannerDay(2026, 1, 16)))
      #expect(model.tasks[0].scheduledDay == PlannerDay(2026, 1, 16))
      #expect(model.drop([TaskDragItem(id: id)], on: nil))
      #expect(model.tasks[0].scheduledDay == nil)

      #expect(!model.drop([TaskDragItem(id: UUID())], on: today))
      #expect(model.lastError == PlannerError.notFound.message)
      #expect(!model.drop([], on: today))
    }
  #endif
}
