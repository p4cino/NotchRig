import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginTasksPlanner

/// Apple Reminders integration: permission gating, listing, mutations, change reloads, and teardown.
@MainActor
struct TasksPlannerRemindersTests {
  // MARK: Start & isolation from local tasks

  @Test func startingNeverPromptsOrFetchesRemindersEvenWhenPreviouslyConnected() async throws {
    let fixture = PlannerFixture(reminderAccess: .granted, remindersConnected: true)
    fixture.reminderSource.stored = [
      PlannerReminder(id: "r1", title: "Buy coffee", listName: "Personal", priority: 1)
    ]
    try fixture.register()
    await settle()
    await fixture.clock.advance(by: 7 * 86_400)

    #expect(!fixture.reminderSource.touched)
    #expect(fixture.reminderSource.prompts == 0)
    #expect(fixture.reminderSource.fetches == 0)
    #expect(!fixture.reminderSource.isObserving)
  }

  @Test func disconnectedAndDeniedRemindersLeaveLocalTasksUnaffected() async throws {
    let fixture = PlannerFixture(reminderAccess: .undetermined)
    let model = try await fixture.appear()
    let taskID = try model.addTask(title: "Local task", on: model.today)
    try model.addNote(text: "Local note")

    #expect(!model.isRemindersConnected)
    #expect(model.reminders.isEmpty)
    #expect(!fixture.reminderSource.touched)
    #expect(model.tasks.map(\.id) == [taskID])
    #expect(model.notes.count == 1)

    fixture.reminderSource.answersPrompt = { false }
    model.connectReminders()
    await settle()

    #expect(!model.isRemindersConnected)
    #expect(model.reminderAccess == .denied)
    #expect(model.reminderError == PlannerReminderError.accessDenied.message)
    #expect(fixture.reminderSource.fetches == 0)
    #expect(!fixture.reminderSource.isObserving)

    try model.setDone(taskID, true)
    try model.addTask(title: "Still works")
    #expect(model.tasks.count == 2)
    #expect(model.tasks.first { $0.id == taskID }?.isDone == true)
  }

  // MARK: Connect flow

  @Test func connectingRemindersGrantedPersistsConnectionAndLoadsSortedReminders() async throws {
    let fixture = PlannerFixture(reminderAccess: .undetermined)
    let cal = fixture.clock.calendar
    let earlier = cal.moment(2026, 1, 13, 9)
    let later = cal.moment(2026, 1, 15, 17)
    fixture.reminderSource.stored = [
      PlannerReminder(id: "undated-low", title: "Someday", dueDate: nil, priority: 9),
      PlannerReminder(id: "due-later", title: "Pay rent", dueDate: later, priority: 5),
      PlannerReminder(
        id: "due-earlier", title: "  Submit report  ", notes: "Q1 deck", dueDate: earlier,
        listName: "Work", priority: 1),
      PlannerReminder(id: "undated-high", title: "Call mom", dueDate: nil, priority: 1),
    ]
    let model = try await fixture.appear()

    model.connectReminders()
    model.connectReminders()
    await settle()

    #expect(fixture.reminderSource.prompts == 1)
    #expect(model.isRemindersConnected)
    #expect(model.reminderAccess == .granted)
    #expect(model.reminderError == nil)
    #expect(fixture.reminderSource.fetches == 1)
    #expect(fixture.reminderSource.isObserving)
    #expect(
      model.sortedReminders.map(\.id) == [
        "due-earlier", "due-later", "undated-high", "undated-low",
      ])
    #expect(model.sortedReminders.first?.title == "Submit report")
    #expect(model.sortedReminders.first?.notes == "Q1 deck")
    #expect(model.sortedReminders.first?.listName == "Work")
    #expect(model.sortedReminders.first?.priorityBucket == .high)
    #expect(model.sortedReminders.first?.isOverdue(relativeTo: model.today, in: cal) == true)

    // Connection survives plugin restart without prompting again.
    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let restarted = try fixture.model()
    #expect(restarted.isRemindersConnected)
    restarted.plannerDidAppear()
    await settle()
    #expect(fixture.reminderSource.prompts == 1)
    #expect(fixture.reminderSource.fetches == 2)
  }

  @Test func preAuthorizedRemindersAreNotReadUntilConnectPressed() async throws {
    let fixture = PlannerFixture(reminderAccess: .granted, remindersConnected: false)
    fixture.reminderSource.stored = [PlannerReminder(id: "r1", title: "Errand")]
    let model = try await fixture.appear()

    #expect(!fixture.reminderSource.touched)
    #expect(model.reminders.isEmpty)

    model.connectReminders()
    await settle()

    #expect(fixture.reminderSource.prompts == 0)
    #expect(model.isRemindersConnected)
    #expect(model.reminders.map(\.title) == ["Errand"])
    #expect(fixture.reminderSource.isObserving)
  }

  @Test func deniedAccessOpensSystemSettingsWithoutPrompting() async throws {
    let fixture = PlannerFixture(reminderAccess: .denied)
    let model = try await fixture.appear()
    #expect(!fixture.reminderSource.touched)

    model.connectReminders()
    await settle()

    #expect(model.reminderAccess == .denied)
    #expect(fixture.reminderSource.prompts == 0)
    #expect(fixture.reminderSource.fetches == 0)
    #expect(fixture.opened.count == 1)
    #expect(fixture.opened.first?.scheme == "x-apple.systempreferences")
    #expect(fixture.opened.first?.absoluteString.contains("Privacy_Reminders") == true)
    #expect(model.reminderError == PlannerReminderError.accessDenied.message)
  }

  @Test func disablingPluginDuringPermissionPromptDiscardsGrant() async throws {
    let fixture = PlannerFixture(reminderAccess: .undetermined)
    fixture.reminderSource.stored = [PlannerReminder(id: "secret", title: "Private")]
    let model = try await fixture.appear()
    fixture.reminderSource.answersPrompt = { [hub = fixture.hub, id = fixture.id] in
      hub.plugins.setEnabled(false, for: id)
      return true
    }

    model.connectReminders()
    await settle()

    #expect(fixture.plugin == nil)
    #expect(!model.isRemindersConnected)
    #expect(model.reminderAccess != .granted)
    #expect(model.reminders.isEmpty)
    #expect(fixture.reminderSource.fetches == 0)
    #expect(!fixture.reminderSource.isObserving)
  }

  // MARK: Completion toggle & creation & error paths

  @Test func togglesCompletionAndCreatesRemindersWithOptionalDueDate() async throws {
    let fixture = PlannerFixture(reminderAccess: .granted)
    let cal = fixture.clock.calendar
    let initial = PlannerReminder(id: "r1", title: "Water plants", listName: "Home", priority: 5)
    fixture.reminderSource.stored = [initial]
    let model = try await fixture.appear()
    #expect(model.reminders.map(\.id) == ["r1"])

    let completed = await model.setReminderCompleted("r1", true)
    #expect(completed)
    #expect(model.reminders.first { $0.id == "r1" }?.isCompleted == true)
    #expect(fixture.reminderSource.stored.first { $0.id == "r1" }?.isCompleted == true)
    #expect(model.reminderError == nil)

    let reopened = await model.setReminderCompleted("r1", false)
    #expect(reopened)
    #expect(model.reminders.first { $0.id == "r1" }?.isCompleted == false)

    let createdNoDue = await model.addReminder(title: "  Pick up mail \n")
    #expect(createdNoDue?.title == "Pick up mail")
    #expect(createdNoDue?.dueDate == nil)

    let tomorrow = PlannerDay(2026, 1, 15)
    let createdDue = await model.addReminder(title: "Dentist", dueDay: tomorrow)
    #expect(createdDue?.title == "Dentist")
    #expect(createdDue?.dueDate == tomorrow.start(in: cal))
    #expect(model.reminders.count == 3)
    #expect(fixture.reminderSource.createdRequests.count == 2)
    #expect(model.reminderError == nil)
  }

  @Test func surfacesClearErrorsWhenValidationAccessOrWritesFail() async throws {
    let disconnected = try await PlannerFixture(reminderAccess: .undetermined).appear()
    #expect(await disconnected.addReminder(title: "Blocked") == nil)
    #expect(disconnected.reminderError == PlannerReminderError.accessDenied.message)
    #expect(await disconnected.setReminderCompleted("r1", true) == false)
    #expect(disconnected.reminderError == PlannerReminderError.accessDenied.message)

    let fixture = PlannerFixture(reminderAccess: .granted)
    fixture.reminderSource.stored = [PlannerReminder(id: "r1", title: "Keep me")]
    let model = try await fixture.appear()

    #expect(await model.addReminder(title: "   ") == nil)
    #expect(model.reminderError == PlannerReminderError.emptyTitle.message)

    #expect(await model.addReminder(title: String(repeating: "x", count: 501)) == nil)
    #expect(model.reminderError == PlannerReminderError.titleTooLong.message)

    #expect(await model.addReminder(title: "Bad day", dueDay: PlannerDay(2026, 2, 30)) == nil)
    #expect(model.reminderError == PlannerError.invalidDay.message)

    fixture.reminderSource.setCompletedError = PlannerReminderError.saveFailed
    #expect(await model.setReminderCompleted("r1", true) == false)
    #expect(model.reminderError == PlannerReminderError.saveFailed.message)
    #expect(model.reminders.first?.isCompleted == false)

    fixture.reminderSource.createError = PlannerReminderError.saveFailed
    #expect(await model.addReminder(title: "Fails") == nil)
    #expect(model.reminderError == PlannerReminderError.saveFailed.message)
    #expect(model.reminders.count == 1)

    fixture.reminderSource.fetchError = PlannerReminderError.unavailable
    fixture.reminderSource.postChange()
    await settle()
    await fixture.clock.advance(by: 0.6)
    #expect(model.reminderError == PlannerReminderError.unavailable.message)
  }

  // MARK: External changes & synchronous stop teardown

  @Test func burstOfExternalReminderChangesCoalescesIntoOneReload() async throws {
    let fixture = PlannerFixture(reminderAccess: .granted)
    fixture.reminderSource.stored = [PlannerReminder(id: "r1", title: "Old")]
    let model = try await fixture.appear()
    #expect(fixture.reminderSource.fetches == 1)

    fixture.reminderSource.stored = [PlannerReminder(id: "r2", title: "Updated")]
    for _ in 0..<5 {
      fixture.reminderSource.postChange()
    }
    await settle()
    await fixture.clock.advance(by: 0.4)
    #expect(fixture.reminderSource.fetches == 1)
    await fixture.clock.advance(by: 0.2)
    #expect(fixture.reminderSource.fetches == 2)
    #expect(model.reminders.map(\.title) == ["Updated"])
  }

  @Test func stopSynchronouslyTearsDownObserverAndDropsInFlightAndLateCallbacks() async throws {
    let fixture = PlannerFixture(reminderAccess: .granted)
    fixture.reminderSource.stored = [PlannerReminder(id: "r1", title: "Initial")]
    let model = try await fixture.appear()
    #expect(fixture.reminderSource.isObserving)
    let initialStops = fixture.reminderSource.stopObservingCalls

    // Trigger a reload whose fetch finishes after `stop()`.
    fixture.reminderSource.duringFetch = { [source = fixture.reminderSource] in
      source.stored = [PlannerReminder(id: "late", title: "Late fetch")]
      fixture.hub.plugins.setEnabled(false, for: fixture.id)
    }
    fixture.reminderSource.postChange()
    await settle()
    await fixture.clock.advance(by: 0.6)

    #expect(fixture.plugin == nil)
    #expect(!fixture.reminderSource.isObserving)
    #expect(fixture.reminderSource.stopObservingCalls == initialStops + 1)
    #expect(model.reminders.isEmpty)

    // Subsequent mutations & external notifications do nothing.
    let fetchesAfterStop = fixture.reminderSource.fetches
    fixture.reminderSource.postChange()
    await fixture.clock.advance(by: 1.0)
    #expect(fixture.reminderSource.fetches == fetchesAfterStop)
    #expect(await model.setReminderCompleted("r1", true) == false)
    #expect(await model.addReminder(title: "After stop") == nil)
    #expect(fixture.reminderSource.completedUpdates.isEmpty)
    #expect(fixture.reminderSource.createdRequests.isEmpty)
  }

  @Test func disappearingCancelsObserverAndDropsInFlightFetch() async throws {
    let fixture = PlannerFixture(reminderAccess: .granted)
    fixture.reminderSource.stored = [PlannerReminder(id: "r1", title: "First")]
    let model = try await fixture.appear()
    #expect(fixture.reminderSource.isObserving)
    let stopsBefore = fixture.reminderSource.stopObservingCalls

    fixture.reminderSource.duringFetch = {
      model.plannerDidDisappear()
    }
    fixture.reminderSource.postChange()
    await settle()
    await fixture.clock.advance(by: 0.6)

    #expect(!fixture.reminderSource.isObserving)
    #expect(fixture.reminderSource.stopObservingCalls == stopsBefore + 1)
    // In-flight fetch result was dropped after disappear.
    #expect(model.reminders.map(\.title) == ["First"])

    let fetches = fixture.reminderSource.fetches
    fixture.reminderSource.postChange()
    await fixture.clock.advance(by: 1.0)
    #expect(fixture.reminderSource.fetches == fetches)
  }

  @Test func noOpReminderSourceIsSafeDefault() async throws {
    let noOp = NoOpReminderSource()
    #expect(noOp.access == .undetermined)
    #expect(try await noOp.requestAccess() == false)
    #expect(try await noOp.fetchReminders().isEmpty)
    await #expect(throws: PlannerReminderError.unavailable) {
      try await noOp.setCompleted(id: "x", isCompleted: true)
    }
    await #expect(throws: PlannerReminderError.unavailable) {
      try await noOp.createReminder(title: "x", dueDate: nil)
    }
    noOp.startObservingChanges {}
    noOp.stopObserving()
  }

  @Test func reminderPriorityNormalizationAndDueText() {
    let cal = Calendar.planner("UTC", firstWeekday: 2)
    let today = PlannerDay(2026, 1, 14)
    let high = PlannerReminder(id: "h", title: " ", notes: "  ", priority: -2)
    #expect(high.title == "Untitled Reminder")
    #expect(high.notes == nil)
    #expect(high.priority == 0)
    #expect(high.priorityBucket == .none)

    let urgent = PlannerReminder(
      id: "u", title: "Urgent", dueDate: cal.moment(2026, 1, 14, 15), priority: 2)
    #expect(urgent.priorityBucket == .high)
    #expect(urgent.dueText(relativeTo: today, in: cal) == "Today")
    #expect(!urgent.isOverdue(relativeTo: today, in: cal))

    let med = PlannerReminder(
      id: "m", title: "Med", dueDate: cal.moment(2026, 1, 15, 9), priority: 5)
    #expect(med.priorityBucket == .medium)
    #expect(med.dueText(relativeTo: today, in: cal) == "Tomorrow")

    let low = PlannerReminder(
      id: "l", title: "Low", dueDate: cal.moment(2026, 1, 12, 9), priority: 42)
    #expect(low.priority == 9)
    #expect(low.priorityBucket == .low)
    #expect(low.isOverdue(relativeTo: today, in: cal))
  }
}
