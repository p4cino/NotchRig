#if os(macOS)
  import Foundation
  import NotchTestSupport
  import Testing

  @testable import PluginBookmarks
  @testable import PluginClipboardOCR
  @testable import PluginTasksPlanner

  /// Invented data for the everyday plugins that keep something of the user's: bookmarks, tasks
  /// and the events next to them.
  enum DemoProductivity {
    /// A library the way a few weeks of use leaves it.
    static func bookmarks() throws -> BookmarkLibrary {
      var library = BookmarkLibrary()
      let reading = try library.addFolder(named: "Reading", id: UUID())
      let work = try library.addFolder(named: "Work", id: UUID())
      let now = Date()

      func save(
        _ url: String, _ title: String, folder: BookmarkFolder? = nil, tags: [String] = [],
        note: String = "", ago hours: Double
      ) throws {
        let saved = Date(timeIntervalSinceNow: -hours * 3_600)
        let outcome = try library.save(
          BookmarkURL.validate(url), title: title, now: saved, id: UUID())
        try library.update(
          outcome.bookmark.id,
          with: BookmarkEdit(
            title: outcome.bookmark.title, folderID: folder?.id, tags: tags, note: note),
          now: saved)
      }

      try save(
        "https://www.swift.org/blog/", "Swift.org Blog", folder: reading, tags: ["swift"],
        ago: 80)
      try save(
        "https://developer.apple.com/documentation/swiftui", "SwiftUI | Apple Developer",
        folder: work, tags: ["swift", "ui"], note: "Check the new glass effect APIs", ago: 52)
      try save(
        "https://www.hackingwithswift.com/", "Hacking with Swift", folder: reading,
        tags: ["swift", "learning"], ago: 30)
      try save(
        "https://github.com/p4cino/cmw-ai-apple", "p4cino/cmw-ai-apple", folder: work,
        tags: ["notch"], ago: 6)
      try save(
        "https://open-meteo.com/en/docs", "Open-Meteo Weather Forecast API", tags: ["api"],
        ago: 1.5)
      _ = now
      return library
    }

    /// A week of tasks: some in the inbox, some on a day, one done.
    static func tasks(calendar: Calendar = .current) -> [PlannerTask] {
      let gregorian = PlannerEnvironment.gregorian(like: calendar)
      let today = Date()
      func day(_ offset: Int) -> PlannerDay {
        let date = gregorian.date(byAdding: .day, value: offset, to: today) ?? today
        return PlannerDay(date, in: gregorian)
      }
      var position = 0.0
      func task(_ title: String, on day: PlannerDay? = nil, done: Bool = false) -> PlannerTask {
        position += 1
        return PlannerTask(
          id: UUID(), title: title, createdAt: today.addingTimeInterval(-86_400 * 2),
          scheduledDay: day, completedAt: done ? today.addingTimeInterval(-3_600) : nil,
          position: position)
      }
      return [
        task("Reply to the design review"),
        task("Book flights for the conference"),
        task("Renew the domain"),
        task("Prepare the release notes", on: day(0)),
        task("Review the open pull requests", on: day(0)),
        task("Write the retro agenda", on: day(1)),
        task("Pay the invoice", on: day(2)),
        task("Send the weekly report", on: day(0), done: true),
      ]
    }

    static func notes() -> [PlannerNote] {
      let now = Date()
      return [
        PlannerNote(
          id: UUID(), text: "Ask about the Process Tap permission wording.",
          createdAt: now.addingTimeInterval(-7_200), updatedAt: now.addingTimeInterval(-7_200))
      ]
    }

    /// Reminders of a few lists: one overdue and important, two due soon, one without a date.
    static func reminders(calendar: Calendar = .current) -> [PlannerReminder] {
      let today = Date()
      func due(_ day: Int, hour: Int) -> Date {
        let base = calendar.date(byAdding: .day, value: day, to: today) ?? today
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: base) ?? base
      }
      return [
        PlannerReminder(
          id: "r1", title: "Submit the expense report", dueDate: due(-1, hour: 17),
          listName: "Work", priority: 1),
        PlannerReminder(
          id: "r2", title: "Call the dentist", dueDate: due(0, hour: 12), listName: "Personal"),
        PlannerReminder(
          id: "r3", title: "Buy oat milk and coffee", dueDate: due(1, hour: 9),
          listName: "Groceries"),
        PlannerReminder(id: "r4", title: "Renew the passport", listName: "Personal"),
      ]
    }

    /// Meetings over the next days, so each day of the planner has something in it.
    static func events(calendar: Calendar = .current) -> [PlannerEvent] {
      let today = Date()
      func event(_ id: String, _ title: String, day: Int, hour: Int, minutes: Int = 45)
        -> PlannerEvent
      {
        let base = calendar.date(byAdding: .day, value: day, to: today) ?? today
        let start =
          calendar.date(bySettingHour: hour, minute: 0, second: 0, of: base) ?? base
        return PlannerEvent(
          id: id, title: title, start: start,
          end: start.addingTimeInterval(TimeInterval(minutes * 60)))
      }
      return [
        event("e1", "Daily stand-up", day: 0, hour: 9, minutes: 15),
        event("e2", "Design review", day: 0, hour: 14),
        event("e3", "1:1 with Anna", day: 1, hour: 11, minutes: 30),
        event("e4", "Sprint planning", day: 2, hour: 10, minutes: 90),
        event("e5", "Release sync", day: 3, hour: 16),
      ]
    }
  }

  /// The planner with its tasks, calendar events and reminders. Nothing of EventKit or SwiftData is
  /// behind it.
  @MainActor
  final class DemoPlanner {
    private let taskStore = FakeTaskStore(
      tasks: DemoProductivity.tasks(), notes: DemoProductivity.notes())
    private let events = MockPlannerEventSource(access: .granted)
    private let reminders = MockPlannerReminderSource(access: .granted)

    init() {
      events.stored = DemoProductivity.events()
      reminders.stored = DemoProductivity.reminders()
    }

    func makePlugin() -> TasksPlannerPlugin {
      let taskStore = taskStore
      return TasksPlannerPlugin(
        makeStore: { taskStore }, source: events, reminderSource: reminders,
        presenter: FakeQuickAddPresenter(),
        environment: PlannerEnvironment(
          calendar: { .current }, now: { Date() },
          sleep: { try await Task.sleep(for: .seconds($0)) },
          observeTimeChanges: { _ in try? await Task.sleep(for: .seconds(1_000_000)) },
          open: { _ in }))
    }

    /// Presses Connect Calendar in the planner, which reads events once the view is on screen.
    func connectCalendar(_ model: TasksPlannerModel) async {
      model.connectCalendar()
      await settle()
    }

    /// Presses Connect Reminders after the inbox has been emptied into the week, so that the
    /// reminders below it are not pushed out of the fixed height of the tab.
    func connectReminders(_ model: TasksPlannerModel) async throws {
      model.plannerDidAppear()
      for (index, task) in model.board.inbox.enumerated() {
        try model.schedule(task.id, on: model.today.adding(days: index + 1, in: model.calendar))
      }
      model.connectReminders()
      try await waitUntil { model.reminders.count == self.reminders.stored.count }
    }
  }

  /// The clipboard history of a day of work, and the screen text recognition beside it. The
  /// pasteboard itself is empty and never read, and the screen is never captured.
  @MainActor
  final class DemoClipboard {
    let clock = FakeClipboardClock()
    let screenOCR = ScreenOCRFakes()

    func services(thumbnail: Data) -> ClipboardServices {
      let now = Date()
      func item(_ content: ClipboardContent, minutes: Double, pinned: Bool = false, app: String)
        -> ClipboardItem
      {
        ClipboardItem(
          content: content, contentHash: UUID().uuidString,
          capturedAt: now.addingTimeInterval(-minutes * 60), isPinned: pinned,
          sourceAppBundleID: app)
      }
      let scan = ClipboardImageInfo(
        width: 1_284, height: 862, byteCount: 412_000, thumbnailPNG: thumbnail,
        ocrText: "Invoice 2026/12/0417\nTotal due: 1 249,00 PLN\nPayment by 2027-01-15")
      let storage = InMemoryClipboardStorage(items: [
        item(.text("brew install --cask notch-hub"), minutes: 2, app: "com.apple.Terminal"),
        item(
          .link(URL(string: "https://github.com/acme/mobile-app/pull/482")!), minutes: 9,
          app: "com.apple.Safari"),
        item(.image(scan), minutes: 17, app: "com.apple.screencaptureui"),
        item(
          .text("Ship the passkey flow behind a flag, then enable it for 10% of users."),
          minutes: 48, pinned: true, app: "com.apple.Notes"),
      ])
      return makeFakeClipboardServices(clock: clock, storage: storage, screenOCR: screenOCR)
        .services
    }

    /// "Recognize Text from Screen" after the user dragged over a checklist: the selection, the
    /// capture and the recognition are fakes, and the result is the text below.
    func recognizeScreenText(in model: ScreenOCRModel) async throws {
      screenOCR.recognizer.setText(Self.screenText)
      let settles = settleSleepCount
      model.recognizeFromScreen()
      try await waitUntil { self.screenOCR.selector.isShowing }
      screenOCR.selector.complete(.screenOCRSample)
      try await waitUntil { self.settleSleepCount > settles }
      await clock.advance(by: ScreenOCRModel.captureSettleDelay)
      try await waitUntil {
        if case .result = model.state { return true }
        return false
      }
    }

    /// How many times the model has waited for the overlay to leave the screen before capturing.
    private var settleSleepCount: Int {
      clock.recordedSleepDurations.filter { $0 == ScreenOCRModel.captureSettleDelay }.count
    }

    private static let screenText = """
      Release checklist: v2.4
      1. Freeze the branch on Friday
      2. Run the full regression suite
      3. Publish the release notes
      4. Announce it in #general
      """
  }
#endif
