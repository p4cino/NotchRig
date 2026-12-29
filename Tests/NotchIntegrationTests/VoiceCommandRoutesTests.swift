import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing
import VoiceCaptureWiring

@testable import NotchCore
@testable import PluginBookmarks
@testable import PluginKeepAwake
@testable import PluginTimers
@testable import PluginVoiceCapture

@MainActor
private final class VoiceKeySleepToken: SleepAssertionToken {
  private let onRelease: @MainActor () -> Void
  private var isReleased = false

  init(onRelease: @escaping @MainActor () -> Void) { self.onRelease = onRelease }

  func release() {
    guard !isReleased else { return }
    isReleased = true
    onRelease()
  }
}

@MainActor
private final class VoiceKeySleepDriver: SleepAssertionDriver {
  private(set) var acquireCount = 0
  private(set) var releaseCount = 0

  func acquire(mode: KeepAwakeMode, reason: String) throws -> any SleepAssertionToken {
    acquireCount += 1
    return VoiceKeySleepToken { [weak self] in self?.releaseCount += 1 }
  }
}

/// Voice Capture reaches Timers, Bookmarks and Keep Awake by command key. Each key it can emit,
/// for every intent, must be a command the target plugin really registers; otherwise a renamed key
/// would silently break voice. The plugins are real, with fake clocks, drivers and services.
@MainActor
struct VoiceCommandRoutesTests {
  private let clock = TestClock()
  private let driver = VoiceKeySleepDriver()
  private let bookmarkStore = MemoryBookmarkStore()
  private let browsers = FakeBrowserAutomation()
  private let opener = RecordingOpener()
  private let hub = NotchHub(store: InMemoryStore())

  init() throws {
    try registerAll()
  }

  private func registerAll() throws {
    try hub.plugins.register(TimersPlugin.self) { [clock] in
      TimersPlugin(time: clock.timeSource)
    }
    try hub.plugins.register(KeepAwakePlugin.self) { [clock, driver] in
      KeepAwakePlugin(
        driver: driver,
        time: KeepAwakeTimeSource(
          now: { clock.now }, sleep: { try await clock.sleep($0) }))
    }
    hub.plugins.setEnabled(true, for: KeepAwakePlugin.manifest.id)
    try hub.plugins.register(BookmarksPlugin.self) { [clock, bookmarkStore, browsers, opener] in
      BookmarksPlugin(services: {
        BookmarksServices(
          store: bookmarkStore, automation: browsers, opener: opener,
          now: { clock.now }, makeID: { UUID() }, sleep: { try await clock.sleep($0) })
      })
    }
    hub.plugins.setEnabled(true, for: BookmarksPlugin.manifest.id)
  }

  private func registered(_ id: ContributionID) -> Bool {
    hub.commands.search("").contains { $0.id == id }
  }

  // MARK: The contract: every emitted key is registered by its plugin

  @Test(arguments: VoiceTimerKind.allCases)
  func everyTimerKeyIsRegisteredByTimers(kind: VoiceTimerKind) {
    let route = VoiceCommandRoutes.timer(kind)
    #expect(route.plugin == TimersPlugin.manifest.id)
    #expect(registered(route), "Timers registers no command \(route.key)")
  }

  @Test func theBookmarkKeyIsRegisteredByBookmarks() {
    let route = VoiceCommandRoutes.saveBookmark
    #expect(route.plugin == BookmarksPlugin.manifest.id)
    #expect(registered(route), "Bookmarks registers no command \(route.key)")
  }

  @Test(arguments: VoiceKeepAwakeAction.allCases)
  func everyKeepAwakeKeyIsRegisteredByKeepAwake(action: VoiceKeepAwakeAction) {
    let route = VoiceCommandRoutes.keepAwake(action)
    #expect(route.plugin == KeepAwakePlugin.manifest.id)
    if action == .stop {
      // Offered only while a session runs, so start one first.
      #expect(!registered(route))
      #expect(hub.commands.perform(VoiceCommandRoutes.keepAwake(.oneHour)))
    }
    #expect(registered(route), "Keep Awake registers no command \(route.key)")
  }

  @Test func everyKeepAwakeActionHasItsOwnKey() {
    let keys = VoiceKeepAwakeAction.allCases.map { VoiceCommandRoutes.keepAwake($0).key }
    #expect(Set(keys).count == keys.count)
    #expect(Set(VoiceTimerKind.allCases.map { VoiceCommandRoutes.timer($0).key }).count == 2)
  }

  // MARK: The dispatcher built on those routes

  private func timersModel() throws -> TimersModel {
    let plugin = try #require(hub.plugins.activePlugin(TimersPlugin.manifest.id) as? TimersPlugin)
    return try #require(plugin.model)
  }

  private func keepAwakeModel() throws -> KeepAwakeModel {
    let plugin = try #require(
      hub.plugins.activePlugin(KeepAwakePlugin.manifest.id) as? KeepAwakePlugin)
    return try #require(plugin.model)
  }

  @Test func theFocusIntentStartsAFocusTimer() throws {
    let dispatcher = VoiceDispatcherFactory.make(hub: hub)
    #expect(dispatcher.startTimer(.focus, nil) == .performed)
    #expect(try timersModel().session?.kind == .focus)
    #expect(hub.activities.ranked.count == 1)
  }

  @Test func theFocusIntentWithDurationStartsExactCountdownWithoutChangingConfig() throws {
    let dispatcher = VoiceDispatcherFactory.make(hub: hub)
    let originalFocusMinutes = try timersModel().configuration.focusMinutes
    #expect(dispatcher.startTimer(.focus, 15) == .performed)
    #expect(try timersModel().session?.kind == .focus)
    #expect(try timersModel().session?.countdown.duration == 900)
    #expect(try timersModel().configuration.focusMinutes == originalFocusMinutes)
    #expect(hub.activities.ranked.count == 1)
  }

  @Test func thePomodoroIntentStartsAPomodoro() throws {
    let dispatcher = VoiceDispatcherFactory.make(hub: hub)
    #expect(dispatcher.startTimer(.pomodoro, nil) == .performed)
    let kind = try #require(try timersModel().session?.kind)
    guard case .pomodoro = kind else {
      Issue.record("Expected a Pomodoro session, got \(kind)")
      return
    }
    #expect(hub.activities.ranked.count == 1)
  }

  @Test(arguments: [
    (VoiceKeepAwakeAction.fifteenMinutes, KeepAwakePreset.fifteenMinutes),
    (.thirtyMinutes, .thirtyMinutes),
    (.oneHour, .oneHour),
    (.indefinite, .indefinite),
  ])
  func eachKeepAwakeDurationStartsItsOwnPreset(
    action: VoiceKeepAwakeAction, preset: KeepAwakePreset
  ) throws {
    let dispatcher = VoiceDispatcherFactory.make(hub: hub)
    #expect(dispatcher.keepAwake(action) == .performed)
    #expect(try keepAwakeModel().session?.preset == preset)
  }

  @Test func theKeepAwakeIntentsStartAndStopASession() {
    let dispatcher = VoiceDispatcherFactory.make(hub: hub)
    #expect(dispatcher.keepAwake(.stop) == .failed("Keep Awake is not currently active."))
    #expect(dispatcher.keepAwake(.thirtyMinutes) == .performed)
    #expect(driver.acquireCount == 1)
    #expect(dispatcher.keepAwake(.stop) == .performed)
    #expect(driver.releaseCount == 1)
  }

  @Test func theBookmarkIntentRunsTheSaveCommand() {
    let dispatcher = VoiceDispatcherFactory.make(hub: hub)
    #expect(dispatcher.saveBookmark() == .performed)
  }

  @Test func aDisabledTargetAnswersUnavailable() {
    hub.plugins.setEnabled(false, for: TimersPlugin.manifest.id)
    hub.plugins.setEnabled(false, for: BookmarksPlugin.manifest.id)
    hub.plugins.setEnabled(false, for: KeepAwakePlugin.manifest.id)
    let dispatcher = VoiceDispatcherFactory.make(hub: hub)
    #expect(dispatcher.startTimer(.focus, nil) == .unavailable(pluginName: "Timers"))
    #expect(dispatcher.startTimer(.focus, 15) == .unavailable(pluginName: "Timers"))
    #expect(dispatcher.saveBookmark() == .unavailable(pluginName: "Bookmarks"))
    #expect(dispatcher.keepAwake(.toggle) == .unavailable(pluginName: "Keep Awake"))
    #expect(driver.acquireCount == 0)
  }

  @Test func tasksAreUnavailableWhenThePlannerIsNotRunning() {
    let dispatcher = VoiceDispatcherFactory.make(hub: hub)
    #expect(dispatcher.addTask("Milk", nil) == .unavailable(pluginName: "Tasks & Planner"))
    #expect(dispatcher.addNote("Idea") == .unavailable(pluginName: "Tasks & Planner"))
  }
}
