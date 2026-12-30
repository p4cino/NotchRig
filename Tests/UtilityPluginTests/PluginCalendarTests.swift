import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginCalendar

@MainActor
struct PluginCalendarTests {
  @MainActor
  final class OpenedURLs {
    var paths: [String] = []
    var last: URL?
  }

  private let clock = TestClock()
  private let store = InMemoryStore()
  private let hub: NotchRig
  private let opened = OpenedURLs()
  private let id = CalendarPlugin.manifest.id

  init() {
    hub = NotchRig(store: store)
  }

  /// Registers the plugin, which starts it, and waits until it has loaded.
  @discardableResult
  private func start(
    access: CalendarAccess = .granted,
    events: [CalendarEvent] = []
  ) async throws -> MockCalendarSource {
    let source = MockCalendarSource(access: access)
    source.snapshot = CalendarSnapshot(
      calendars: ["work", "home"].map {
        CalendarInfo(id: $0, title: $0, account: "iCloud", color: nil)
      },
      events: events)
    try register(source)
    await settle()
    return source
  }

  private func register(_ source: MockCalendarSource) throws {
    let environment = clock.calendarEnvironment { [opened] url in
      opened.last = url
      opened.paths.append(url.path)
    }
    try hub.plugins.register(CalendarPlugin.self) {
      CalendarPlugin(source: source, environment: environment)
    }
  }

  private func activeModel() throws -> CalendarModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? CalendarPlugin)
    return try #require(plugin.model)
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }
  private var commandKeys: Set<String> { Set(hub.commands.search("").map(\.id.key)) }

  private func perform(_ query: String) throws {
    let command = try #require(hub.commands.search(query).first)
    #expect(hub.commands.perform(command.id))
  }

  // MARK: Permission

  @Test func isEnabledByDefaultButNeverPromptsByItself() async throws {
    let source = try await start(access: .undetermined)
    #expect(CalendarPlugin.manifest.isEnabledByDefault)
    #expect(CalendarPlugin.manifest.permissions == [.calendars])

    await clock.advance(by: 7 * 86_400)
    #expect(source.prompts == 0)
    #expect(source.reads.isEmpty)
    #expect(source.observers.isEmpty)
    #expect(clock.sleeperCount == 0)
    #expect(commandKeys == [CommandKey.connect])
  }

  @Test func disabledPluginNeverTouchesCalendar() async throws {
    let source = MockCalendarSource(access: .granted)
    hub.settings.values = try JSONDecoder().decode(
      NotchSettings.Values.self, from: Data(#"{"pluginOverrides": {"\#(id)": false}}"#.utf8))
    try register(source)
    await clock.advance(by: 86_400)

    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(source.accessReads == 0)
    #expect(source.prompts == 0)
    #expect(source.reads.isEmpty)
    #expect(source.observers.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func connectingPromptsOnceAndLoads() async throws {
    let source = try await start(access: .undetermined, events: [.stub("sync", from: 5, to: 30)])
    try perform("connect calendar")
    try perform("connect calendar")
    await settle()

    #expect(source.prompts == 1)
    #expect(try activeModel().access == .granted)
    #expect(activities.map(\.title) == ["sync"])
    #expect(source.observers.count == 1)
    #expect(!commandKeys.contains(CommandKey.connect))
  }

  @Test func refusalLeadsToSystemSettingsInsteadOfAnotherPrompt() async throws {
    let source = try await start(access: .undetermined)
    source.answersPrompt = { false }
    try perform("connect")
    await settle()
    #expect(try activeModel().access == .denied)
    #expect(source.observers.isEmpty)

    try perform("connect")
    await settle()
    #expect(source.prompts == 1)
    #expect(opened.last?.scheme == "x-apple.systempreferences")
  }

  @Test func failedPromptCanBeRepeated() async throws {
    let source = try await start(access: .undetermined)
    source.answersPrompt = { throw CocoaError(.userCancelled) }
    try perform("connect")
    await settle()
    #expect(try activeModel().access == .undetermined)

    source.answersPrompt = { true }
    try perform("connect")
    await settle()
    #expect(try activeModel().access == .granted)
  }

  @Test func disablingDuringPromptDiscardsGrant() async throws {
    let source = try await start(access: .undetermined, events: [.stub("sync", from: 5, to: 30)])
    source.answersPrompt = { [hub, id] in
      hub.plugins.setEnabled(false, for: id)
      return true
    }
    try perform("connect")
    await settle()

    #expect(source.reads.isEmpty)
    #expect(source.observers.isEmpty)
    #expect(activities.isEmpty)
  }

  @Test func followsAccessChangedInSystemSettings() async throws {
    let source = try await start(events: [.stub("sync", from: 5, to: 30)])
    let model = try activeModel()
    #expect(!activities.isEmpty)

    source.storedAccess = .denied
    model.checkAccess()
    await settle()
    #expect(activities.isEmpty)
    #expect(model.days.isEmpty)
    #expect(model.calendars.isEmpty)
    #expect(source.observers.isEmpty)
    #expect(clock.sleeperCount == 0)
    #expect(commandKeys == [CommandKey.connect])

    source.storedAccess = .granted
    model.checkAccess()
    await settle()
    #expect(activities.map(\.title) == ["sync"])
  }

  @Test func staleChangeNotificationAfterRevocationDoesNotReload() async throws {
    let source = try await start(events: [.stub("sync", from: 5, to: 30)])
    let model = try activeModel()
    let staleHandler = try #require(source.observers.values.first)

    source.storedAccess = .denied
    model.checkAccess()
    await settle()
    let readsAfterRevocation = source.reads.count

    // Simulates an `onChange` hop that was already queued when access was revoked.
    staleHandler()
    await clock.advance(by: CalendarModel.changeDelay)

    #expect(source.reads.count == readsAfterRevocation)
    #expect(model.days.isEmpty)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Live Activities

  @Test func showsMeetingFromLeadTimeUntilItsEnd() async throws {
    try await start(events: [.stub("sync", from: 60, to: 90)])
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 1)

    await clock.advance(by: 50 * 60 - 1)
    #expect(activities.isEmpty)

    await clock.advance(by: 1)
    let start = Date(timeIntervalSinceReferenceDate: 3600)
    #expect(activities.map(\.content) == [.countdown(start - 600...start)])
    #expect(activities.map(\.action?.title) == ["Join"])

    await clock.advance(by: 600)
    #expect(activities.map(\.content) == [.text("Now")])
    #expect(activities.map(\.action?.title) == ["Join"])

    await clock.advance(by: 30 * 60)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 1, "only the wait for midnight is left")
  }

  @Test func wakesOnlyAtTransitions() async throws {
    let source = try await start(events: [.stub("sync", from: 60, to: 90)])
    let model = try activeModel()
    let initial = model.agenda.date
    for _ in 0..<49 {
      await clock.advance(by: 60)
    }
    #expect(model.agenda.date == initial)
    #expect(source.reads.count == 1)
  }

  @Test func survivesSystemClockMovingBack() async throws {
    try await start(events: [.stub("sync", from: 60, to: 90)])
    await clock.advance(by: 50 * 60 - 1)
    clock.setBack(by: 60)
    await clock.advance(by: 60)
    #expect(activities.isEmpty)
    await clock.advance(by: 1)
    #expect(activities.map(\.title) == ["sync"])
    #expect(clock.sleeperCount == 1)
  }

  @Test func joinButtonOpensItsOwnMeeting() async throws {
    try await start(events: [.stub("a", from: -30, to: 30), .stub("b", from: 5, to: 60)])
    #expect(activities.map(\.title) == ["b", "a"])

    for item in hub.activities.ranked {
      #expect(hub.performAction(of: item))
    }
    #expect(opened.paths == ["/b", "/a"])
  }

  @Test func meetingWithoutLinkHasNoJoinButton() async throws {
    try await start(events: [.stub("lunch", from: 5, to: 60, joinable: false)])
    let item = try #require(hub.activities.ranked.first)
    #expect(item.activity.action == nil)
    #expect(!hub.performAction(of: item))
    #expect(opened.paths.isEmpty)
  }

  @Test func ignoresDismissedMeetingsAndHiddenCalendars() async throws {
    try await start(events: [
      .stub("declined", from: 2, to: 30, isDismissed: true),
      .stub("private", from: 3, to: 30, calendar: "home"),
      .stub("sync", from: 5, to: 30),
    ])
    let model = try activeModel()
    #expect(activities.map(\.title) == ["private"])

    let home = try #require(model.calendars.first { $0.id == "home" })
    model.setVisible(false, home)
    #expect(activities.map(\.title) == ["sync"])
    #expect(model.days.first?.events.map(\.title) == ["sync"])

    model.setVisible(true, home)
    #expect(activities.map(\.title) == ["private"])
  }

  @Test func changingLeadTimeAppliesAtOnce() async throws {
    try await start(events: [.stub("sync", from: 30, to: 60)])
    let model = try activeModel()
    #expect(activities.isEmpty)
    model.preferences.leadMinutes = 45
    #expect(activities.map(\.title) == ["sync"])
    model.preferences.leadMinutes = 5
    #expect(activities.isEmpty)
    await clock.advance(by: 25 * 60)
    #expect(activities.map(\.title) == ["sync"])
  }

  // MARK: Reloading

  @Test func burstOfChangesCausesOneReload() async throws {
    let source = try await start()
    source.snapshot.events = [.stub("new", from: 5, to: 30)]
    for _ in 0..<5 {
      source.postChange()
      await settle()
    }
    #expect(source.reads.count == 1)

    await clock.advance(by: CalendarModel.changeDelay)
    #expect(source.reads.count == 2)
    #expect(source.syncs == 0)
    #expect(activities.map(\.title) == ["new"])
  }

  @Test func outdatedLoadIsDiscarded() async throws {
    let source = try await start(events: [.stub("old", from: 5, to: 30)])
    let model = try activeModel()
    source.duringSnapshot = { [clock] in
      try? await clock.sleep(10)
    }
    model.refresh()
    await settle()
    source.snapshot.events = [.stub("new", from: 5, to: 30)]
    source.duringSnapshot = {}
    model.refresh()
    await clock.advance(by: 10)

    #expect(activities.map(\.title) == ["new"])
  }

  @Test func midnightMovesTheWeekForward() async throws {
    let source = try await start()
    let model = try activeModel()
    #expect(model.days.count == DaySchedule.daysPerWeek)
    let today = try #require(model.days.first?.date)

    source.snapshot.events = [.stub("tomorrow", from: 1445, to: 1500)]
    await clock.advance(by: 86_400)
    #expect(model.days.first?.date == today + 86_400)
    #expect(source.reads.map(\.start) == [today, today + 86_400])
    #expect(activities.map(\.title) == ["tomorrow"])
    #expect(clock.sleeperCount == 1)
  }

  // MARK: Commands

  @Test func commandsFollowState() async throws {
    let source = try await start(events: [.stub("sync", from: 60, to: 90)])
    #expect(commandKeys == [CommandKey.refresh, CommandKey.joinNext])

    try perform("join next meeting")
    #expect(opened.paths == ["/sync"])

    try perform("refresh calendar")
    await settle()
    #expect(source.syncs == 1)

    await clock.advance(by: 61 * 60)
    #expect(commandKeys == [CommandKey.refresh, CommandKey.joinCurrent])
    try perform("join next meeting")
    #expect(opened.paths == ["/sync", "/sync"])

    await clock.advance(by: 30 * 60)
    #expect(commandKeys == [CommandKey.refresh])
  }

  // MARK: Disabling

  @Test func disablingLeavesNothingBehind() async throws {
    weak var source: MockCalendarSource?
    weak var model: CalendarModel?
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(CalendarPlugin.self) { [clock] in
      let mock = MockCalendarSource(access: .granted)
      mock.snapshot.events = [.stub("a", from: -5, to: 30), .stub("b", from: 5, to: 30)]
      source = mock
      return CalendarPlugin(source: mock, environment: clock.calendarEnvironment())
    }
    await settle()
    model = (hub.plugins.activePlugin(id) as? CalendarPlugin)?.model
    #expect(model != nil)
    #expect(hub.activities.ranked.count == 2)
    #expect(source?.observers.count == 1)
    #expect(clock.sleeperCount == 1)
    source?.postChange()
    await settle()
    #expect(clock.sleeperCount == 2)

    hub.plugins.setEnabled(false, for: id)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    await settle()
    #expect(clock.sleeperCount == 0)
    #expect(model == nil, "the model must be released")
    #expect(source == nil, "the calendar database must be released with its observer")

    await clock.advance(by: 86_400)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func resultOfLoadInProgressIsDroppedAfterDisabling() async throws {
    let source = try await start(events: [.stub("sync", from: 5, to: 30)])
    source.duringSnapshot = { [hub, id] in hub.plugins.setEnabled(false, for: id) }
    try activeModel().refresh()
    await settle()

    #expect(source.reads.count == 2)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Preferences

  @Test func preferencesSurviveDisabling() async throws {
    try await start()
    let model = try activeModel()
    model.preferences.leadMinutes = 15
    model.preferences.layout = .week
    model.preferences.hiddenCalendarIDs = ["home"]
    let expected = model.preferences
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    #expect(try activeModel().preferences == expected)
  }

  @Test(arguments: [(-5, 1), (0, 1), (30, 30), (999, 60)])
  func clampsLeadTime(minutes: Int, expected: Int) throws {
    var preferences = CalendarPreferences()
    preferences.leadMinutes = minutes
    #expect(preferences.leadMinutes == expected)

    let json = Data(#"{"leadMinutes": \#(minutes), "layout": "year"}"#.utf8)
    let decoded = try JSONDecoder().decode(CalendarPreferences.self, from: json)
    #expect(decoded.leadMinutes == expected)
    #expect(decoded.layout == .day)
  }
}
