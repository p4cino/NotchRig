import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginTimers

@MainActor
private final class SpyTimerNotifier: TimerNotifier {
  struct NotificationCall: Equatable {
    let title: String
    let body: String
    let playSound: Bool
  }

  var authorizationResult = false
  var authorizationHandler: (@MainActor () async -> Bool)?
  private(set) var requestAuthorizationCalls = 0
  private(set) var notifications: [NotificationCall] = []
  private(set) var soundOnlyCalls = 0

  func requestAuthorization() async -> Bool {
    requestAuthorizationCalls += 1
    if let authorizationHandler {
      return await authorizationHandler()
    }
    return authorizationResult
  }

  func notifyCompletion(title: String, body: String, playSound: Bool) async {
    notifications.append(NotificationCall(title: title, body: body, playSound: playSound))
  }

  func playSoundOnly() {
    soundOnlyCalls += 1
  }
}

@MainActor
struct TimersPersistenceTests {
  private let id = TimersPlugin.manifest.id

  private func makeHub(
    store: InMemoryStore,
    clock: TestClock,
    notifier: SpyTimerNotifier
  ) throws -> NotchRig {
    let hub = NotchRig(store: store)
    try hub.plugins.register(TimersPlugin.self) {
      TimersPlugin(time: clock.timeSource, notifier: notifier)
    }
    return hub
  }

  private func activeModel(in hub: NotchRig) throws -> TimersModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? TimersPlugin)
    return try #require(plugin.model)
  }

  private func persistedSession(in store: InMemoryStore) -> TimersModel.Session? {
    store.value(TimersModel.Session.self, forKey: "plugin.\(id).\(TimersModel.sessionKey)")
  }

  private func persistedStopwatch(in store: InMemoryStore) -> Stopwatch? {
    store.value(Stopwatch.self, forKey: "plugin.\(id).\(TimersModel.stopwatchKey)")
  }

  private func preseed(
    _ value: some Encodable,
    forKey key: String,
    in store: InMemoryStore
  ) throws {
    try store.setValue(value, forKey: "plugin.\(id).\(key)")
  }

  // MARK: Codable & backwards compatibility

  @Test func configurationBackwardsCompatibilityAndRoundTrip() throws {
    let legacyJSON = Data(
      #"{"focusMinutes": 30, "shortBreakMinutes": 7, "longBreakMinutes": 20, "roundsBeforeLongBreak": 3}"#
        .utf8
    )
    let legacy = try JSONDecoder().decode(TimersConfiguration.self, from: legacyJSON)
    #expect(legacy.focusMinutes == 30)
    #expect(legacy.shortBreakMinutes == 7)
    #expect(legacy.longBreakMinutes == 20)
    #expect(legacy.roundsBeforeLongBreak == 3)
    #expect(legacy.notifyOnCompletion == false)
    #expect(legacy.playSoundOnCompletion == true)

    let invalidTypesJSON = Data(
      #"{"notifyOnCompletion": "yes", "playSoundOnCompletion": 123}"#.utf8
    )
    let fallback = try JSONDecoder().decode(TimersConfiguration.self, from: invalidTypesJSON)
    #expect(fallback.notifyOnCompletion == false)
    #expect(fallback.playSoundOnCompletion == true)

    var custom = TimersConfiguration()
    custom.focusMinutes = 45
    custom.notifyOnCompletion = true
    custom.playSoundOnCompletion = false
    let encoded = try JSONEncoder().encode(custom)
    let decoded = try JSONDecoder().decode(TimersConfiguration.self, from: encoded)
    #expect(decoded == custom)
  }

  @Test func sessionAndStopwatchCodableRoundTrip() throws {
    let start = Date(timeIntervalSinceReferenceDate: 1000)
    var pausedFocus = Countdown(duration: 1500, startingAt: start)
    pausedFocus.pause(at: start + 300)
    var stopwatch = Stopwatch(startingAt: start)
    stopwatch.recordLap(at: start + 42)
    stopwatch.recordLap(at: start + 95)
    stopwatch.pause(at: start + 120)

    let sessions: [TimersModel.Session] = [
      .init(kind: .focus, countdown: Countdown(duration: 1500, startingAt: start)),
      .init(kind: .focus, countdown: pausedFocus),
      .init(
        kind: .pomodoro(.focus(round: 2)), countdown: Countdown(duration: 1500, startingAt: start)),
      .init(
        kind: .pomodoro(.shortBreak(afterRound: 2)),
        countdown: Countdown(duration: 300, startingAt: start)),
      .init(kind: .pomodoro(.longBreak), countdown: Countdown(duration: 900, startingAt: start)),
    ]

    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    for session in sessions {
      let roundTripped = try decoder.decode(TimersModel.Session.self, from: encoder.encode(session))
      #expect(roundTripped == session)
    }

    let roundTrippedStopwatch = try decoder.decode(Stopwatch.self, from: encoder.encode(stopwatch))
    #expect(roundTrippedStopwatch == stopwatch)
    #expect(roundTrippedStopwatch.laps == [42, 95])
  }

  // MARK: Opt-in notification authorization

  @Test func neverPromptsAtStartEvenWhenPreviouslyOptedIn() throws {
    let store = InMemoryStore()
    var config = TimersConfiguration()
    config.notifyOnCompletion = true
    try preseed(config, forKey: TimersModel.configurationKey, in: store)

    let notifier = SpyTimerNotifier()
    let clock = TestClock()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)

    #expect(model.configuration.notifyOnCompletion == true)
    #expect(notifier.requestAuthorizationCalls == 0)
  }

  @Test func notificationToggleRequestsAccessOnlyWhenEnabling() async throws {
    let store = InMemoryStore()
    let notifier = SpyTimerNotifier()
    notifier.authorizationResult = true
    let clock = TestClock()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)

    model.setNotifyOnCompletion(false)
    await settle()
    #expect(notifier.requestAuthorizationCalls == 0)

    model.setNotifyOnCompletion(true)
    await settle()
    #expect(notifier.requestAuthorizationCalls == 1)
    #expect(model.configuration.notifyOnCompletion == true)
    #expect(model.notificationStatusMessage == nil)

    let saved = store.value(
      TimersConfiguration.self, forKey: "plugin.\(id).\(TimersModel.configurationKey)")
    #expect(saved?.notifyOnCompletion == true)

    model.setNotifyOnCompletion(false)
    await settle()
    #expect(notifier.requestAuthorizationCalls == 1)
    #expect(model.configuration.notifyOnCompletion == false)
  }

  @Test func deniedNotificationRequestRevertsToFalseWithMessage() async throws {
    let store = InMemoryStore()
    let notifier = SpyTimerNotifier()
    notifier.authorizationResult = false
    let clock = TestClock()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)

    model.setNotifyOnCompletion(true)
    await settle()

    #expect(notifier.requestAuthorizationCalls == 1)
    #expect(model.configuration.notifyOnCompletion == false)
    #expect(model.notificationStatusMessage != nil)
    #expect(model.isRequestingNotificationPermission == false)
  }

  @Test func disablingWhilePermissionPendingRevertsCleanly() async throws {
    let store = InMemoryStore()
    let notifier = SpyTimerNotifier()
    var pendingContinuation: CheckedContinuation<Bool, Never>?
    notifier.authorizationHandler = {
      await withCheckedContinuation { continuation in
        pendingContinuation = continuation
      }
    }
    let clock = TestClock()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)

    model.setNotifyOnCompletion(true)
    model.setNotifyOnCompletion(true)  // Duplicate while pending must not re-prompt.
    await settle()
    #expect(notifier.requestAuthorizationCalls == 1)
    #expect(model.isRequestingNotificationPermission == true)

    hub.plugins.setEnabled(false, for: id)
    pendingContinuation?.resume(returning: true)
    await settle()

    #expect(model.configuration.notifyOnCompletion == false)
    let saved = store.value(
      TimersConfiguration.self, forKey: "plugin.\(id).\(TimersModel.configurationKey)")
    #expect(saved == nil)
  }

  @Test func togglingOffWhilePermissionPendingIgnoresLateGrant() async throws {
    let store = InMemoryStore()
    let notifier = SpyTimerNotifier()
    var pendingContinuation: CheckedContinuation<Bool, Never>?
    notifier.authorizationHandler = {
      await withCheckedContinuation { continuation in
        pendingContinuation = continuation
      }
    }
    let clock = TestClock()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)

    model.setNotifyOnCompletion(true)
    await settle()
    model.setNotifyOnCompletion(false)
    pendingContinuation?.resume(returning: true)
    await settle()

    #expect(model.configuration.notifyOnCompletion == false)
    #expect(model.isRequestingNotificationPermission == false)
  }

  // MARK: Alert modes and triggers

  @Test func alertModesSoundOnlyNotifyWithSoundNotifySilentAndSilent() async throws {
    let cases:
      [(notify: Bool, sound: Bool, expectedNotifications: [Bool], expectedSoundOnly: Int)] =
        [
          (false, true, [], 1),
          (true, true, [true], 0),
          (true, false, [false], 0),
          (false, false, [], 0),
        ]

    for testCase in cases {
      let store = InMemoryStore()
      var config = TimersConfiguration()
      config.focusMinutes = 1
      config.notifyOnCompletion = testCase.notify
      config.playSoundOnCompletion = testCase.sound
      try preseed(config, forKey: TimersModel.configurationKey, in: store)

      let notifier = SpyTimerNotifier()
      let clock = TestClock()
      let hub = try makeHub(store: store, clock: clock, notifier: notifier)
      let model = try activeModel(in: hub)

      model.startFocus()
      await clock.advance(by: 60)

      #expect(notifier.notifications.map(\.playSound) == testCase.expectedNotifications)
      #expect(notifier.soundOnlyCalls == testCase.expectedSoundOnly)
    }
  }

  @Test func pomodoroAlertsFireOnNaturalTransitionsOnly() async throws {
    let store = InMemoryStore()
    var config = TimersConfiguration()
    config.focusMinutes = 1
    config.shortBreakMinutes = 1
    config.longBreakMinutes = 1
    config.roundsBeforeLongBreak = 2
    config.notifyOnCompletion = true
    config.playSoundOnCompletion = true
    try preseed(config, forKey: TimersModel.configurationKey, in: store)

    let notifier = SpyTimerNotifier()
    let clock = TestClock()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)

    model.startPomodoro()
    model.skipPhase()
    model.toggleSessionPause()
    model.toggleSessionPause()
    #expect(notifier.notifications.isEmpty)
    #expect(notifier.soundOnlyCalls == 0)

    // Complete short break 1 -> focus 2
    await clock.advance(by: 60)
    // Complete focus 2 -> long break
    await clock.advance(by: 60)
    // Complete long break -> focus 1
    await clock.advance(by: 60)

    model.cancelSession()
    model.startStopwatch()
    model.resetStopwatch()
    hub.plugins.setEnabled(false, for: id)
    await settle()

    #expect(notifier.notifications.count == 3)
    #expect(notifier.notifications[0].title == "Break Over")
    #expect(notifier.notifications[0].body == "Starting Pomodoro 2.")
    #expect(notifier.notifications[1].title == "Focus Complete")
    #expect(notifier.notifications[1].body == "Time for a long break.")
    #expect(notifier.notifications[2].title == "Break Over")
    #expect(notifier.notifications[2].body == "Starting Pomodoro 1.")
    #expect(notifier.soundOnlyCalls == 0)
  }

  // MARK: Restart persistence

  @Test func runningFocusRestoresAndCompletesAfterRemainingTime() async throws {
    let store = InMemoryStore()
    let clock = TestClock()
    let firstNotifier = SpyTimerNotifier()
    let firstHub = try makeHub(store: store, clock: clock, notifier: firstNotifier)
    let firstModel = try activeModel(in: firstHub)
    firstModel.startFocus()
    let expectedEnd = clock.now + 25 * 60

    await clock.advance(by: 600)
    firstHub.plugins.setEnabled(false, for: id)
    await settle()
    #expect(clock.sleeperCount == 0)
    #expect(persistedSession(in: store) != nil)

    let secondNotifier = SpyTimerNotifier()
    let secondHub = try makeHub(store: store, clock: clock, notifier: secondNotifier)
    secondHub.plugins.setEnabled(true, for: id)
    let secondModel = try activeModel(in: secondHub)
    await settle()
    #expect(secondModel.session?.kind == .focus)
    #expect(secondModel.session?.countdown.remaining(at: clock.now) == 900)
    #expect(
      secondHub.activities.ranked.first?.activity.content == .countdown(clock.now...expectedEnd))
    #expect(clock.sleeperCount == 1)
    #expect(secondNotifier.soundOnlyCalls == 0)

    await clock.advance(by: 900)
    #expect(secondModel.session == nil)
    #expect(persistedSession(in: store) == nil)
    #expect(secondHub.activities.ranked.first?.activity == .focusComplete)
    #expect(secondNotifier.soundOnlyCalls == 1)
  }

  @Test func pausedFocusAndPomodoroRestoreWithoutArmingDriver() throws {
    let store = InMemoryStore()
    let clock = TestClock()
    let firstHub = try makeHub(store: store, clock: clock, notifier: SpyTimerNotifier())
    let firstModel = try activeModel(in: firstHub)
    firstModel.startPomodoro()
    firstModel.toggleSessionPause()

    firstHub.plugins.setEnabled(false, for: id)
    #expect(persistedSession(in: store)?.countdown.isPaused == true)

    let secondHub = try makeHub(store: store, clock: clock, notifier: SpyTimerNotifier())
    secondHub.plugins.setEnabled(true, for: id)
    let secondModel = try activeModel(in: secondHub)
    #expect(secondModel.session?.kind == .pomodoro(.focus(round: 1)))
    #expect(secondModel.session?.countdown.isPaused == true)
    #expect(secondHub.activities.ranked.first?.activity.content == .text("25:00"))
    #expect(clock.sleeperCount == 0)
  }

  @Test func focusExpiredRecentlyClearsBeforeNoticeAndAlertsOnce() async throws {
    let store = InMemoryStore()
    let clock = TestClock()
    let start = clock.now
    let expired = TimersModel.Session(
      kind: .focus,
      countdown: Countdown(duration: 1500, startingAt: start - 1510)
    )
    try preseed(expired, forKey: TimersModel.sessionKey, in: store)

    let notifier = SpyTimerNotifier()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)

    #expect(model.session == nil)
    #expect(persistedSession(in: store) == nil)
    #expect(hub.activities.ranked.first?.activity == .focusComplete)
    #expect(notifier.soundOnlyCalls == 1)
    await settle()
    #expect(clock.sleeperCount == 1)

    // Relaunching during the 8s notice must not repeat the notice or alert.
    hub.plugins.setEnabled(false, for: id)
    let relaunchNotifier = SpyTimerNotifier()
    let relaunchHub = try makeHub(store: store, clock: clock, notifier: relaunchNotifier)
    relaunchHub.plugins.setEnabled(true, for: id)
    #expect(try activeModel(in: relaunchHub).session == nil)
    #expect(relaunchHub.activities.ranked.isEmpty)
    #expect(relaunchNotifier.soundOnlyCalls == 0)

    // Also verify auto-dismissal on a fresh expired restore.
    try preseed(expired, forKey: TimersModel.sessionKey, in: store)
    let autoDismissHub = try makeHub(store: store, clock: clock, notifier: SpyTimerNotifier())
    autoDismissHub.plugins.setEnabled(true, for: id)
    #expect(autoDismissHub.activities.ranked.first?.activity == .focusComplete)
    await clock.advance(by: TimersModel.completionNoticeDuration)
    #expect(autoDismissHub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func focusExpiredOverOneHourAgoSuppressesStaleAlert() async throws {
    let store = InMemoryStore()
    let clock = TestClock()
    let staleFocus = TimersModel.Session(
      kind: .focus,
      countdown: Countdown(
        duration: 1500,
        startingAt: clock.now - 1500 - TimersModel.staleCompletionThreshold - 1
      )
    )
    try preseed(staleFocus, forKey: TimersModel.sessionKey, in: store)

    let notifier = SpyTimerNotifier()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)

    #expect(try activeModel(in: hub).session == nil)
    #expect(persistedSession(in: store) == nil)
    #expect(hub.activities.ranked.first?.activity == .focusComplete)
    #expect(notifier.notifications.isEmpty)
    #expect(notifier.soundOnlyCalls == 0)

    await clock.advance(by: TimersModel.completionNoticeDuration)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func pomodoroExpiredRecentlyAdvancesAccuratelyAndAlertsOnce() async throws {
    let store = InMemoryStore()
    let clock = TestClock()
    // Default cycle: 25m focus, 5m short, 25m focus, 5m short, 25m focus, 5m short, 25m focus, 15m long.
    // Focus 1 ended 2 minutes ago -> should be in shortBreak(afterRound: 1) with 3 minutes left.
    let expired = TimersModel.Session(
      kind: .pomodoro(.focus(round: 1)),
      countdown: Countdown(duration: 1500, startingAt: clock.now - 1500 - 120)
    )
    try preseed(expired, forKey: TimersModel.sessionKey, in: store)

    let notifier = SpyTimerNotifier()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)
    await settle()

    #expect(model.session?.kind == .pomodoro(.shortBreak(afterRound: 1)))
    #expect(model.session?.countdown.duration == 300)
    #expect(model.session?.countdown.remaining(at: clock.now) == 180)
    #expect(persistedSession(in: store)?.kind == .pomodoro(.shortBreak(afterRound: 1)))
    #expect(clock.sleeperCount == 1)
    #expect(notifier.soundOnlyCalls == 1)
  }

  @Test func pomodoroExpiredAcrossMultipleDaysAdvancesModuloWithoutLooping() async throws {
    let store = InMemoryStore()
    let clock = TestClock()
    // Default cycle duration = 4 * 1500 + 3 * 300 + 900 = 7800s.
    // 30 days = 2_592_000s = 332 * 7800 + 2400s.
    // Starting after focus 1: 300 (short 1) + 1500 (focus 2) + 300 (short 2) + 300 into focus 3.
    let overdue: TimeInterval = 30 * 24 * 3600
    let expired = TimersModel.Session(
      kind: .pomodoro(.focus(round: 1)),
      countdown: Countdown(duration: 1500, startingAt: clock.now - 1500 - overdue)
    )
    try preseed(expired, forKey: TimersModel.sessionKey, in: store)

    let notifier = SpyTimerNotifier()
    let hub = try makeHub(store: store, clock: clock, notifier: notifier)
    let model = try activeModel(in: hub)
    await settle()

    #expect(model.session?.kind == .pomodoro(.focus(round: 3)))
    #expect(model.session?.countdown.duration == 1500)
    #expect(model.session?.countdown.remaining(at: clock.now) == 1200)
    #expect(persistedSession(in: store)?.kind == .pomodoro(.focus(round: 3)))
    #expect(clock.sleeperCount == 1)
    #expect(notifier.notifications.isEmpty)
    #expect(notifier.soundOnlyCalls == 0)
  }

  @Test func stopwatchRunningAndPausedRestoreWithLaps() async throws {
    let store = InMemoryStore()
    let clock = TestClock()
    let start = clock.now

    let firstHub = try makeHub(store: store, clock: clock, notifier: SpyTimerNotifier())
    let firstModel = try activeModel(in: firstHub)
    firstModel.startStopwatch()
    await clock.advance(by: 30)
    firstModel.recordLap()
    await clock.advance(by: 15)
    firstHub.plugins.setEnabled(false, for: id)

    let secondHub = try makeHub(store: store, clock: clock, notifier: SpyTimerNotifier())
    secondHub.plugins.setEnabled(true, for: id)
    let secondModel = try activeModel(in: secondHub)
    #expect(secondModel.stopwatch?.phase == .running(since: start))
    #expect(secondModel.stopwatch?.laps == [30])
    #expect(secondHub.activities.ranked.first?.activity.content == .elapsed(since: start))

    await clock.advance(by: 15)
    secondModel.toggleStopwatchPause()
    secondHub.plugins.setEnabled(false, for: id)

    let thirdHub = try makeHub(store: store, clock: clock, notifier: SpyTimerNotifier())
    thirdHub.plugins.setEnabled(true, for: id)
    let thirdModel = try activeModel(in: thirdHub)
    #expect(thirdModel.stopwatch?.isPaused == true)
    #expect(thirdModel.stopwatch?.elapsed(at: clock.now) == 60)
    #expect(thirdModel.stopwatch?.laps == [30])
    #expect(thirdHub.activities.ranked.first?.activity.content == .text("1:00"))
    #expect(clock.sleeperCount == 0)
  }

  @Test func cancelAndResetClearPersistedStateWhileStopPreservesIt() async throws {
    let store = InMemoryStore()
    let clock = TestClock()
    let hub = try makeHub(store: store, clock: clock, notifier: SpyTimerNotifier())
    let model = try activeModel(in: hub)

    model.startFocus()
    model.startStopwatch()
    #expect(persistedSession(in: store) != nil)
    #expect(persistedStopwatch(in: store) != nil)

    // Direct stop() cancels driver without clearing persisted state.
    let plugin = try #require(hub.plugins.activePlugin(id) as? TimersPlugin)
    await settle()
    #expect(clock.sleeperCount == 1)
    plugin.stop()
    await settle()
    #expect(clock.sleeperCount == 0)
    #expect(persistedSession(in: store) != nil)
    #expect(persistedStopwatch(in: store) != nil)

    // Re-enable and explicitly cancel / reset.
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    let restored = try activeModel(in: hub)
    #expect(restored.session != nil)
    #expect(restored.stopwatch != nil)

    restored.cancelSession()
    restored.resetStopwatch()
    #expect(persistedSession(in: store) == nil)
    #expect(persistedStopwatch(in: store) == nil)

    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    let afterClear = try activeModel(in: hub)
    #expect(afterClear.session == nil)
    #expect(afterClear.stopwatch == nil)
  }

  @Test func focusCompletionClearsPersistedSessionBeforeNoticeSleep() async throws {
    let store = InMemoryStore()
    let clock = TestClock()
    let hub = try makeHub(store: store, clock: clock, notifier: SpyTimerNotifier())
    let model = try activeModel(in: hub)
    model.startFocus()

    await clock.advance(by: 25 * 60)
    #expect(model.session == nil)
    #expect(persistedSession(in: store) == nil)
    #expect(hub.activities.ranked.first?.activity == .focusComplete)

    // Stop during the 8s notice: next launch must stay idle.
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    #expect(try activeModel(in: hub).session == nil)
    #expect(hub.activities.ranked.isEmpty)
  }

  #if os(macOS)
    @Test func macTimerNotifierSafelySkipsNotificationsOutsideAppBundle() async {
      let notifier = MacTimerNotifier(bundleURL: URL(fileURLWithPath: "/tmp/NotchCoreTests.xctest"))
      let granted = await notifier.requestAuthorization()
      #expect(granted == false)
      await notifier.notifyCompletion(title: "Focus Complete", body: "Done.", playSound: false)
    }
  #endif
}
