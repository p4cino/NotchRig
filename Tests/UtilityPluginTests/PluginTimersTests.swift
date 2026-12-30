import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginTimers

@MainActor
struct PluginTimersTests {
  private let clock = TestClock()
  private let hub = NotchRig(store: InMemoryStore())
  private let id = TimersPlugin.manifest.id

  init() throws {
    try hub.plugins.register(TimersPlugin.self) { [clock] in TimersPlugin(time: clock.timeSource) }
  }

  private func activeModel() throws -> TimersModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? TimersPlugin)
    return try #require(plugin.model)
  }

  private var activityTitles: [String] { hub.activities.ranked.map(\.activity.title) }
  private var commandKeys: Set<String> { Set(hub.commands.search("").map(\.id.key)) }

  @Test func isEnabledByDefaultAndIdle() throws {
    #expect(TimersPlugin.manifest.isEnabledByDefault)
    #expect(TimersPlugin.manifest.permissions == [.notifications])
    #expect(try activeModel().session == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
    #expect(commandKeys == ["focus.start", "pomodoro.start", "stopwatch.start"])
  }

  @Test func focusTimerCompletesAndClearsItsNotice() async throws {
    let model = try activeModel()
    model.startFocus()
    let end = clock.now + 25 * 60
    #expect(hub.activities.ranked.first?.activity.content == .countdown(clock.now...end))

    await clock.advance(by: 25 * 60 - 1)
    #expect(model.session != nil)

    await clock.advance(by: 1)
    #expect(model.session == nil)
    #expect(hub.activities.ranked.first?.activity == .focusComplete)

    await clock.advance(by: TimersModel.completionNoticeDuration)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func startingAgainDuringNoticeKeepsNewTimer() async throws {
    let model = try activeModel()
    model.startFocus()
    await clock.advance(by: 25 * 60)
    model.startFocus()
    await clock.advance(by: TimersModel.completionNoticeDuration)

    #expect(model.session != nil)
    #expect(activityTitles == ["Focus"])
    #expect(clock.sleeperCount == 1)
  }

  @Test func pausedTimerRunsNoTaskAndKeepsRemainingTime() async throws {
    let model = try activeModel()
    model.startFocus()
    await clock.advance(by: 5 * 60)
    model.toggleSessionPause()
    await settle()

    #expect(clock.sleeperCount == 0)
    #expect(hub.activities.ranked.first?.activity.content == .text("20:00"))

    await clock.advance(by: 3600)
    model.toggleSessionPause()
    #expect(model.session?.countdown.remaining(at: clock.now) == 1200.0)

    await clock.advance(by: 20 * 60)
    #expect(model.session == nil)
  }

  @Test func timerSurvivesSystemClockMovingBack() async throws {
    let model = try activeModel()
    model.startFocus()
    await clock.advance(by: 25 * 60 - 1)
    clock.setBack(by: 60)
    await clock.advance(by: 61)
    #expect(model.session == nil)
  }

  @Test func pomodoroAlternatesAndEndsCycleWithLongBreak() async throws {
    let model = try activeModel()
    model.startPomodoro()

    var titles: [String?] = []
    for _ in 0..<9 {
      titles.append(model.session?.title)
      await clock.advance(by: try #require(model.session).countdown.duration)
    }

    #expect(
      titles == [
        "Pomodoro 1", "Short Break", "Pomodoro 2", "Short Break", "Pomodoro 3", "Short Break",
        "Pomodoro 4", "Long Break", "Pomodoro 1",
      ])
    #expect(clock.sleeperCount == 1)
  }

  @Test func skipMovesToNextPomodoroPhaseOnly() async throws {
    let model = try activeModel()
    model.startPomodoro()
    model.skipPhase()
    #expect(model.session?.kind == .pomodoro(.shortBreak(afterRound: 1)))

    model.startFocus()
    model.skipPhase()
    #expect(model.session?.kind == .focus)
    await settle()
    #expect(clock.sleeperCount == 1)
  }

  @Test func stopwatchExcludesPausedTimeAndNeedsNoTask() async throws {
    let model = try activeModel()
    model.startStopwatch()
    #expect(hub.activities.ranked.first?.activity.content == .elapsed(since: clock.now))

    await clock.advance(by: 90)
    model.toggleStopwatchPause()
    await clock.advance(by: 600)
    #expect(hub.activities.ranked.first?.activity.content == .text("1:30"))

    model.toggleStopwatchPause()
    await clock.advance(by: 10)
    #expect(model.stopwatch?.elapsed(at: clock.now) == 100)
    #expect(clock.sleeperCount == 0)

    model.resetStopwatch()
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func recordsLapsOnlyWhileRunning() async throws {
    let model = try activeModel()
    model.recordLap()
    #expect(model.stopwatch == nil)

    model.startStopwatch()
    await clock.advance(by: 30)
    model.recordLap()
    await clock.advance(by: 45)
    model.recordLap()
    model.toggleStopwatchPause()
    model.recordLap()

    #expect(model.stopwatch?.laps == [30, 75])
    #expect(!commandKeys.contains("stopwatch.lap"))
  }

  @Test func timerAndStopwatchAreShownSimultaneously() throws {
    let model = try activeModel()
    model.startFocus()
    model.startStopwatch()
    #expect(Set(hub.activities.visible.map(\.activity.title)) == ["Focus", "Stopwatch"])

    hub.activities.inferredContext = .development
    #expect(activityTitles == ["Focus", "Stopwatch"])
  }

  @Test func commandsFollowStateAndDriveTimers() throws {
    let model = try activeModel()
    let start = try #require(hub.commands.search("start pomodoro").first)
    #expect(hub.commands.perform(start.id))
    #expect(model.session?.kind == .pomodoro(.first))
    #expect(
      commandKeys == [
        "focus.start", "pomodoro.start", "pomodoro.skip", "session.toggle", "session.cancel",
        "stopwatch.start",
      ])

    let cancel = try #require(hub.commands.search("cancel").first)
    hub.commands.perform(cancel.id)
    #expect(model.session == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandKeys == ["focus.start", "pomodoro.start", "stopwatch.start"])
  }

  @Test func disablingStopsEverything() async throws {
    weak var model: TimersModel?
    try {
      model = try activeModel()
      model?.startPomodoro()
      model?.startStopwatch()
    }()
    await settle()
    #expect(clock.sleeperCount == 1)

    hub.plugins.setEnabled(false, for: id)
    await settle()

    #expect(clock.sleeperCount == 0)
    #expect(model == nil, "the model must be released")
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandKeys.isEmpty)

    await clock.advance(by: 24 * 3600)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func configurationSurvivesDisabling() throws {
    try activeModel().configuration.focusMinutes = 50
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)

    let model = try activeModel()
    model.startFocus()
    #expect(model.session?.countdown.duration == 3000.0)
  }

  @Test func configurationClampsInvalidPersistedAndMutatedValues() throws {
    let store = InMemoryStore()
    store.setData(
      Data(#"{"focusMinutes": -10, "shortBreakMinutes": 999, "roundsBeforeLongBreak": 0}"#.utf8),
      forKey: "plugin.\(id).\(TimersModel.configurationKey)"
    )
    let persistedHub = NotchRig(store: store)
    try persistedHub.plugins.register(TimersPlugin.self) { [clock] in
      TimersPlugin(time: clock.timeSource)
    }

    let plugin = try #require(persistedHub.plugins.activePlugin(id) as? TimersPlugin)
    let model = try #require(plugin.model)
    #expect(model.configuration.focusMinutes == 1)
    #expect(model.configuration.shortBreakMinutes == 180)
    #expect(model.configuration.longBreakMinutes == 15)
    #expect(model.configuration.roundsBeforeLongBreak == 1)

    model.configuration.focusMinutes = 0
    #expect(model.configuration.focusMinutes == 1)
    model.startFocus()
    #expect(model.session?.countdown.duration == 60.0)
  }

  @Test(arguments: [
    (-5.0, "0:00"),
    (TimeInterval.nan, "0:00"),
    (TimeInterval.infinity, "0:00"),
    (0.0, "0:00"),
    (59.6, "1:00"),
    (754.0, "12:34"),
    (3661.0, "1:01:01"),
  ])
  func formatsClock(interval: TimeInterval, expected: String) {
    #expect(TimeFormat.clock(interval) == expected)
  }

  @Test func countdownClampsNegativeDuration() {
    let countdown = Countdown(duration: -10, startingAt: clock.now)
    #expect(countdown.duration == 0)
    #expect(countdown.remaining(at: clock.now) == 0)
  }

  @Test func configurationDoesNotPersistWhenUnchanged() throws {
    let store = InMemoryStore()
    let freshHub = NotchRig(store: store)
    try freshHub.plugins.register(TimersPlugin.self) { [clock] in
      TimersPlugin(time: clock.timeSource)
    }
    let plugin = try #require(freshHub.plugins.activePlugin(id) as? TimersPlugin)
    let model = try #require(plugin.model)
    model.configuration.focusMinutes = 25
    #expect(store.storage.isEmpty)
  }

  @Test func startFocusWithDurationClampsAndPreservesConfiguredFocusMinutes() throws {
    let model = try activeModel()
    let originalFocusMinutes = model.configuration.focusMinutes

    model.startFocus(durationMinutes: 15)
    #expect(model.session?.kind == .focus)
    #expect(model.session?.countdown.duration == 900)
    #expect(model.configuration.focusMinutes == originalFocusMinutes)

    model.startFocus(durationMinutes: 0)
    #expect(model.session?.countdown.duration == 60)
    #expect(model.configuration.focusMinutes == originalFocusMinutes)

    model.startFocus(durationMinutes: 999)
    #expect(model.session?.countdown.duration == TimeInterval(180 * 60))
    #expect(model.configuration.focusMinutes == originalFocusMinutes)
  }

  @Test func pluginStartFocusReturnsFalseWhenStopped() throws {
    let plugin = try #require(hub.plugins.activePlugin(id) as? TimersPlugin)
    #expect(plugin.startFocus(durationMinutes: 10))
    #expect(plugin.model?.session?.countdown.duration == 600)
    #expect(plugin.model?.configuration.focusMinutes == 25)

    hub.plugins.setEnabled(false, for: id)
    #expect(!plugin.startFocus(durationMinutes: 10))
  }
}
