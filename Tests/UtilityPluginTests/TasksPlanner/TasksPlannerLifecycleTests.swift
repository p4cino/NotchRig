import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginTasksPlanner

/// Starting, stopping, switching off, and what happens when the Command Palette or another feature
/// adds something.
@MainActor
struct TasksPlannerLifecycleTests {
  // MARK: Manifest

  @Test func isDisabledByDefaultAndDeclaresCalendarsAndReminders() {
    let manifest = TasksPlannerPlugin.manifest
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == nil)
    #expect(manifest.permissions == [.calendars, .reminders])
    #expect(manifest.category == .productivity)
  }

  // MARK: Start and stop

  @Test func startingDoesNothingButOfferTheCommands() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    try fixture.register()
    await settle()
    await fixture.clock.advance(by: 7 * 86_400)

    #expect(fixture.pluginsCreated == 1)
    #expect(fixture.storesOpened == 0)
    #expect(!fixture.source.touched)
    #expect(!fixture.reminderSource.touched)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.clock.timeObserverCount == 0)
    #expect(fixture.presenter.presented.isEmpty)
    #expect(fixture.commandKeys == ["add-task", "add-note"])
  }

  @Test func aSwitchedOffPluginIsNeverCreatedAndTouchesNothing() async throws {
    let fixture = PlannerFixture(access: .granted)
    try fixture.disable()
    try fixture.register()
    await fixture.clock.advance(by: 86_400)

    #expect(fixture.plugin == nil)
    #expect(fixture.pluginsCreated == 0)
    #expect(fixture.storesOpened == 0)
    #expect(!fixture.source.touched)
    #expect(!fixture.reminderSource.touched)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.commandKeys.isEmpty)
  }

  @Test func showingThePlannerOpensTheStoreAndWatchesOnlyTheClock() async throws {
    let fixture = PlannerFixture(access: .undetermined)
    try await fixture.appear()

    #expect(fixture.storesOpened == 1)
    // Neither calendar nor reminders is touched until the user connects them.
    #expect(!fixture.source.touched)
    #expect(!fixture.reminderSource.touched)
    #expect(fixture.clock.sleeperCount == 1)
    #expect(fixture.clock.timeObserverCount == 1)
  }

  @Test func showingThePlannerTwiceLeavesOneOfEverything() async throws {
    let fixture = PlannerFixture(access: .granted)
    let model = try await fixture.appear()
    model.plannerDidAppear()
    model.plannerDidAppear()
    await settle()

    #expect(fixture.storesOpened == 1)
    #expect(fixture.clock.sleeperCount == 1)
    #expect(fixture.clock.timeObserverCount == 1)
    #expect(fixture.source.observers.count == 1)
  }

  @Test func leavingThePlannerCancelsEverythingThatWaits() async throws {
    let fixture = PlannerFixture(access: .granted)
    let model = try await fixture.appear()
    #expect(fixture.clock.sleeperCount == 1)
    #expect(fixture.source.observers.count == 1)

    model.plannerDidDisappear()
    await settle()
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.clock.timeObserverCount == 0)
    #expect(fixture.source.observers.isEmpty)
    let reads = fixture.source.reads.count

    await fixture.clock.advance(by: 3 * 86_400)
    await fixture.clock.fireTimeChange()
    fixture.source.postChange()
    await settle()
    #expect(fixture.source.reads.count == reads)

    // Coming back brings the clock up to date and starts again.
    model.plannerDidAppear()
    await settle()
    #expect(model.today == PlannerDay(2026, 1, 17))
    #expect(fixture.clock.sleeperCount == 1)
    #expect(fixture.source.observers.count == 1)
  }

  @Test func stoppingReleasesEverythingAndNothingArrivesAfterwards() async throws {
    let fixture = PlannerFixture(access: .granted)
    let model = try await fixture.appear()
    try model.addTask(title: "task")
    try model.addNote(text: "note")
    let reads = fixture.source.reads.count

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    await settle()

    #expect(fixture.plugin == nil)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.clock.timeObserverCount == 0)
    #expect(fixture.source.observers.isEmpty)
    #expect(fixture.presenter.dismissals >= 1)
    #expect(fixture.commandKeys.isEmpty)
    #expect(model.tasks.isEmpty)

    await fixture.clock.advance(by: 2 * 86_400)
    await fixture.clock.fireTimeChange()
    fixture.source.postChange()
    await settle()
    #expect(fixture.source.reads.count == reads)
    #expect(throws: PlannerError.notRunning) { try model.addTask(title: "late") }
    #expect(throws: PlannerError.notRunning) { try model.addNote(text: "late") }
    #expect(fixture.store.tasks.count == 1)
  }

  @Test func switchingOffAndOnAgainKeepsTheDataAndStartsClean() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    try model.addTask(title: "stays")

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    await settle()
    #expect(fixture.pluginsCreated == 2)
    #expect(fixture.storesOpened == 1)
    #expect(fixture.clock.sleeperCount == 0)

    let fresh = try fixture.model()
    fresh.plannerDidAppear()
    await settle()
    #expect(fresh.tasks.map(\.title) == ["stays"])
    #expect(fixture.clock.sleeperCount == 1)
  }

  // MARK: Command Palette

  @Test func theCommandsFindQuickAdd() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    #expect(fixture.hub.commands.search("add task").first?.id.key == "add-task")
    #expect(fixture.hub.commands.search("note").first?.id.key == "add-note")
    #expect(fixture.hub.commands.search("todo").first?.id.key == "add-task")
  }

  @Test func addTaskFromThePaletteOpensTheFieldAndAddsWhatIsTyped() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    try fixture.perform("add task")
    await settle()
    #expect(fixture.presenter.presented == [.task])
    // Opening the field does not open the database: only a submission does.
    #expect(fixture.storesOpened == 0)

    let submit = try #require(fixture.presenter.submit)
    #expect(submit("Call the bank", .tomorrow) == .accepted)
    #expect(submit("Water plants", .today) == .accepted)
    #expect(submit("Someday", .inbox) == .accepted)

    let model = try fixture.model()
    let byTitle = Dictionary(uniqueKeysWithValues: model.tasks.map { ($0.title, $0.scheduledDay) })
    #expect(byTitle["Call the bank"] == PlannerDay(2026, 1, 15))
    #expect(byTitle["Water plants"] == PlannerDay(2026, 1, 14))
    #expect(byTitle["Someday"] == .some(nil))
    #expect(fixture.store.tasks.count == 3)
    #expect(fixture.source.accessReads == 0)
  }

  @Test func addNoteFromThePaletteAddsANote() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    try fixture.perform("add note")
    await settle()
    #expect(fixture.presenter.presented == [.note])
    #expect(fixture.presenter.submit?("remember the milk", .inbox) == .accepted)
    #expect(fixture.store.notes.values.map(\.text) == ["remember the milk"])
  }

  @Test func theFieldStaysOpenWithAMessageWhenNothingWasKept() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    try fixture.perform("add task")
    await settle()
    let submit = try #require(fixture.presenter.submit)

    #expect(submit("   ", .inbox) == .rejected(PlannerError.empty.message))
    #expect(
      submit(String(repeating: "x", count: 501), .inbox)
        == .rejected(PlannerError.tooLong.message))
    fixture.storeOpenFails = true
    #expect(submit("fine", .inbox) == .rejected(PlannerError.storageUnavailable.message))
    #expect(fixture.store.tasks.isEmpty)
  }

  @Test func theFieldDoesNotOpenIfThePluginWasSwitchedOffFirst() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    try fixture.perform("add task")
    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    await settle()
    #expect(fixture.presenter.presented.isEmpty)
  }

  @Test func aFieldThatOutlivesThePluginAddsNothing() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    try fixture.perform("add task")
    await settle()
    let submit = try #require(fixture.presenter.submit)

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    #expect(submit("too late", .inbox) == .rejected(PlannerError.notRunning.message))
    #expect(fixture.store.tasks.isEmpty)
  }

  @Test func quickAddFromTheNotchUsesTheSamePath() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    #expect(model.submitQuickAdd(.task, text: "from the notch", target: .today) == .accepted)
    #expect(model.submitQuickAdd(.note, text: "note from the notch", target: .inbox) == .accepted)
    #expect(model.board.tasks(on: PlannerDay(2026, 1, 14)).map(\.title) == ["from the notch"])
    #expect(model.notes.map(\.text) == ["note from the notch"])
  }

  @Test func theTargetDayFollowsTheClockNotTheLastTimeThePlannerWasShown() async throws {
    let fixture = PlannerFixture()
    let model = try await fixture.appear()
    model.plannerDidDisappear()
    await fixture.clock.advance(by: 3 * 86_400)
    #expect(model.submitQuickAdd(.task, text: "x", target: .today) == .accepted)
    #expect(model.tasks[0].scheduledDay == PlannerDay(2026, 1, 17))
  }

  // MARK: Capture by another feature

  @Test func capturesATaskFromPlainValues() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    let capture: any TaskCapture = try #require(fixture.plugin)

    let inbox = try capture.addTask(title: " Book flights ", scheduledOn: nil)
    // Any hour of 23 January 2026: the day that contains it in the user's calendar.
    let friday = fixture.clock.calendar.moment(2026, 1, 23, 22, 30)
    let planned = try capture.addTask(title: "Pack", scheduledOn: friday)

    #expect(fixture.store.tasks[inbox]?.title == "Book flights")
    #expect(fixture.store.tasks[inbox]?.scheduledDay == nil)
    #expect(fixture.store.tasks[planned]?.scheduledDay == PlannerDay(2026, 1, 23))
    let note = try capture.addNote(text: "idea: standing desk")
    #expect(fixture.store.notes[note]?.text == "idea: standing desk")
    #expect(!fixture.source.touched)
  }

  @Test func captureRefusesWhatTheUserCouldNotType() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    let capture = try #require(fixture.plugin)

    #expect(throws: TaskCaptureError.empty) { try capture.addTask(title: " ", scheduledOn: nil) }
    #expect(throws: TaskCaptureError.empty) { try capture.addNote(text: "") }
    #expect(throws: TaskCaptureError.tooLong) {
      try capture.addTask(title: String(repeating: "x", count: 501), scheduledOn: nil)
    }
    #expect(throws: TaskCaptureError.tooLong) {
      try capture.addNote(text: String(repeating: "x", count: PlannerLimits.noteLength + 1))
    }
    #expect(throws: TaskCaptureError.invalidDay) {
      try capture.addTask(title: "x", scheduledOn: .distantFuture)
    }
    #expect(throws: TaskCaptureError.invalidDay) {
      try capture.addTask(title: "x", scheduledOn: .distantPast)
    }
    fixture.storeOpenFails = true
    #expect(throws: TaskCaptureError.storageUnavailable) {
      try capture.addTask(title: "x", scheduledOn: nil)
    }
    #expect(fixture.store.tasks.isEmpty && fixture.store.notes.isEmpty)
  }

  @Test func captureStopsWorkingWhenThePluginIsSwitchedOff() async throws {
    let fixture = PlannerFixture()
    try fixture.register()
    let capture = try #require(fixture.plugin)
    fixture.hub.plugins.setEnabled(false, for: fixture.id)

    #expect(throws: TaskCaptureError.notRunning) {
      try capture.addTask(title: "x", scheduledOn: nil)
    }
    #expect(throws: TaskCaptureError.notRunning) { try capture.addNote(text: "x") }
    #expect(fixture.store.tasks.isEmpty)
  }

  @Test func captureReportsTheLimit() async throws {
    let full = (0..<PlannerLimits.itemCount).map { PlannerTask.stub("t\($0)") }
    let fixture = PlannerFixture(store: FakeTaskStore(tasks: full))
    try fixture.register()
    let capture = try #require(fixture.plugin)
    #expect(throws: TaskCaptureError.limitReached) {
      try capture.addTask(title: "x", scheduledOn: nil)
    }
  }

  // MARK: Files

  @Test func theNotchSendsFilesToOtherPluginsOnly() throws {
    let fixture = PlannerFixture()
    try fixture.register()
    #expect(!(fixture.plugin is any FileDropReceiver))
    #expect(fixture.hub.fileDropTarget == nil)
    #expect(!fixture.hub.fileDragEntered())
    #expect(fixture.hub.host.mode == .compact)
    #expect(!fixture.hub.receiveDroppedFiles([URL(filePath: "/tmp/a.txt")]))
  }

  // MARK: Source code

  private var sources: URL {
    URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Sources/PluginTasksPlanner", directoryHint: .isDirectory)
  }

  private func swiftFiles() throws -> [(name: String, text: String)] {
    let enumerator = try #require(
      FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    return try enumerator.compactMap { $0 as? URL }
      .filter { $0.pathExtension == "swift" }
      .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
  }

  @Test func onlyEventKitAdaptersTouchEventKitWithStrictBoundaries() throws {
    let files = try swiftFiles()
    #expect(files.count > 10)
    let importers = files.filter { $0.text.contains("import EventKit") }.map(\.name).sorted()
    #expect(importers == ["EventKitPlannerSource.swift", "EventKitReminderSource.swift"])

    let eventKit = try #require(files.first { $0.name == "EventKitPlannerSource.swift" }).text
    for forbidden in [
      ".save(", ".remove(", "saveEvent", "removeEvent", "commit(", "EKReminder",
      "EKEvent()", "ToReminders", "requestWriteOnlyAccess", "requestAccess(to:",
    ] {
      #expect(!eventKit.contains(forbidden), "EventKitPlannerSource contains \(forbidden)")
    }
    #expect(eventKit.contains("requestFullAccessToEvents"))

    let reminderKit = try #require(files.first { $0.name == "EventKitReminderSource.swift" }).text
    for forbidden in [
      "requestFullAccessToEvents", "EKEvent(", "requestWriteOnlyAccess", "requestAccess(to:",
      "removeReminder", ".remove(",
    ] {
      #expect(!reminderKit.contains(forbidden), "EventKitReminderSource contains \(forbidden)")
    }
    #expect(reminderKit.contains("requestFullAccessToReminders"))
  }

  @Test func nothingInTheModuleSyncsToACloud() throws {
    let files = try swiftFiles()
    var configurations = 0
    for file in files {
      #expect(!file.text.contains("import CloudKit"), "\(file.name) imports CloudKit")
      // Every place that configures a store says `.none`, the only value that never syncs.
      for part in file.text.components(separatedBy: "cloudKitDatabase:").dropFirst() {
        configurations += 1
        #expect(part.hasPrefix(" .none"), "\(file.name) configures CloudKit")
      }
    }
    #expect(configurations == 1)
  }
}
