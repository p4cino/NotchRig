import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginKeepAwake

@MainActor
private final class FakeSleepAssertionToken: SleepAssertionToken {
  private let id: Int
  private(set) var isReleased = false
  private let onRelease: @MainActor (Int) -> Void

  init(id: Int, onRelease: @escaping @MainActor (Int) -> Void) {
    self.id = id
    self.onRelease = onRelease
  }

  func release() {
    guard !isReleased else { return }
    isReleased = true
    onRelease(id)
  }
}

@MainActor
private final class FakeSleepAssertionDriver: SleepAssertionDriver {
  private(set) var acquireCount = 0
  private(set) var releaseCount = 0
  private(set) var acquiredModes: [KeepAwakeMode] = []
  private(set) var acquiredReasons: [String] = []
  private(set) var events: [String] = []
  private(set) var tokens: [FakeSleepAssertionToken] = []
  var errorToThrow: (any Error)?

  var activeCount: Int {
    tokens.count(where: { !$0.isReleased })
  }

  func acquire(mode: KeepAwakeMode, reason: String) throws -> any SleepAssertionToken {
    if let errorToThrow {
      events.append("acquire-failed:\(mode.rawValue)")
      throw errorToThrow
    }
    acquireCount += 1
    let id = acquireCount
    acquiredModes.append(mode)
    acquiredReasons.append(reason)
    events.append("acquire:\(id):\(mode.rawValue)")
    let token = FakeSleepAssertionToken(id: id) { [weak self] releasedID in
      self?.releaseCount += 1
      self?.events.append("release:\(releasedID)")
    }
    tokens.append(token)
    return token
  }
}

@MainActor
struct PluginKeepAwakeTests {
  private let clock = TestClock()
  private let driver = FakeSleepAssertionDriver()
  private let store = InMemoryStore()
  private let hub: NotchHub
  private let id = KeepAwakePlugin.manifest.id

  private var timeSource: KeepAwakeTimeSource {
    KeepAwakeTimeSource(now: { self.clock.now }, sleep: { try await self.clock.sleep($0) })
  }

  init() throws {
    hub = NotchHub(store: store)
    try hub.plugins.register(KeepAwakePlugin.self) { [driver, timeSource] in
      KeepAwakePlugin(driver: driver, time: timeSource)
    }
    hub.plugins.setEnabled(true, for: id)
  }

  private func activeModel() throws -> KeepAwakeModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? KeepAwakePlugin)
    return try #require(plugin.model)
  }

  private var commandKeys: Set<String> {
    Set(hub.commands.search("").map(\.id.key))
  }

  private static let idleCommandKeys: Set<String> = [
    "keepawake.toggle",
    "keepawake.start.15m",
    "keepawake.start.30m",
    "keepawake.start.1h",
    "keepawake.start.indefinite",
  ]

  @Test func isDisabledByDefaultAndIdle() throws {
    #expect(!KeepAwakePlugin.manifest.isEnabledByDefault)
    #expect(KeepAwakePlugin.manifest.tabGroup == .system)
    #expect(KeepAwakePlugin.manifest.permissions.isEmpty)
    #expect(KeepAwakePlugin.manifest.shortName == "Awake")
    #expect(KeepAwakePlugin.manifest.category == .system)
    #expect(try !activeModel().isActive)
    #expect(driver.acquireCount == 0)
    #expect(driver.activeCount == 0)
    #expect(clock.sleeperCount == 0)
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandKeys == Self.idleCommandKeys)
  }

  @Test(arguments: [
    (KeepAwakePreset.fifteenMinutes, 900.0),
    (KeepAwakePreset.oneHour, 3600.0),
  ])
  func timedPresetAcquiresPublishesAndExpires(
    preset: KeepAwakePreset,
    duration: TimeInterval
  ) async throws {
    let model = try activeModel()
    let start = clock.now
    model.activate(preset: preset)
    await settle()

    #expect(model.isActive)
    #expect(driver.acquireCount == 1)
    #expect(driver.activeCount == 1)
    #expect(clock.sleeperCount == 1)
    #expect(
      hub.activities.ranked.first?.activity.content == .countdown(start...(start + duration)))
    #expect(commandKeys == Self.idleCommandKeys.union(["keepawake.stop", "keepawake.extend.15m"]))

    await clock.advance(by: duration - 1)
    #expect(model.isActive)
    #expect(driver.activeCount == 1)

    await clock.advance(by: 1)
    #expect(!model.isActive)
    #expect(driver.activeCount == 0)
    #expect(driver.releaseCount == 1)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
    #expect(commandKeys == Self.idleCommandKeys)
  }

  @Test func timerSurvivesSystemClockMovingBack() async throws {
    let model = try activeModel()
    model.activate(preset: .fifteenMinutes)
    await clock.advance(by: 15 * 60 - 1)
    clock.setBack(by: 60)
    await clock.advance(by: 60)

    #expect(model.isActive)
    #expect(driver.activeCount == 1)

    await clock.advance(by: 1)
    #expect(!model.isActive)
    #expect(driver.activeCount == 0)
  }

  @Test func indefinitePresetNeedsNoSleeperAndPublishesText() async throws {
    let model = try activeModel()
    model.activate(preset: .indefinite)
    await settle()

    #expect(model.isActive)
    #expect(model.session?.endsAt == nil)
    #expect(driver.acquireCount == 1)
    #expect(driver.activeCount == 1)
    #expect(clock.sleeperCount == 0)
    #expect(hub.activities.ranked.first?.activity.content == .text("Awake"))
    #expect(commandKeys == Self.idleCommandKeys.union(["keepawake.stop"]))
  }

  @Test func switchingPresetsAcquiresNewAssertionBeforeReleasingOld() async throws {
    let model = try activeModel()
    model.activate(preset: .fifteenMinutes)
    model.activate(preset: .oneHour)
    await settle()

    #expect(driver.acquireCount == 2)
    #expect(driver.releaseCount == 1)
    #expect(driver.activeCount == 1)
    #expect(clock.sleeperCount == 1)
    #expect(
      driver.events == [
        "acquire:1:preventDisplaySleep",
        "acquire:2:preventDisplaySleep",
        "release:1",
      ])
    #expect(model.session?.preset == .oneHour)
  }

  @Test func extendPushesDeadlineAndRejectsInvalidOrIndefinite() async throws {
    let model = try activeModel()
    let start = clock.now
    model.activate(preset: .fifteenMinutes)
    await settle()

    model.extend(by: 0)
    model.extend(by: -60)
    model.extend(by: .nan)
    model.extend(by: .infinity)
    #expect(model.session?.endsAt == start + 900)

    model.extend()
    await settle()
    #expect(model.session?.endsAt == start + 1800)
    #expect(hub.activities.ranked.first?.activity.content == .countdown(start...(start + 1800)))
    #expect(clock.sleeperCount == 1)

    await clock.advance(by: 1799)
    #expect(model.isActive)
    await clock.advance(by: 1)
    #expect(!model.isActive)

    model.activate(preset: .indefinite)
    model.extend()
    #expect(model.session?.endsAt == nil)
    #expect(clock.sleeperCount == 0)
  }

  @Test func changingModeWhileActiveReacquiresAndPreservesRemainingTime() async throws {
    let model = try activeModel()
    model.activate(preset: .thirtyMinutes)
    await clock.advance(by: 300)
    let expectedEnd = model.session?.endsAt

    model.preferences.mode = .preventSystemSleep
    await settle()

    #expect(model.session?.mode == .preventSystemSleep)
    #expect(model.session?.endsAt == expectedEnd)
    #expect(driver.acquiredModes == [.preventDisplaySleep, .preventSystemSleep])
    #expect(driver.activeCount == 1)
    #expect(
      driver.events == [
        "acquire:1:preventDisplaySleep",
        "acquire:2:preventSystemSleep",
        "release:1",
      ])

    await clock.advance(by: 1500)
    #expect(!model.isActive)
    #expect(driver.activeCount == 0)

    model.activate(preset: .indefinite)
    model.preferences.mode = .preventDisplaySleep
    #expect(model.session?.mode == .preventDisplaySleep)
    #expect(model.session?.endsAt == nil)
    #expect(driver.activeCount == 1)
    #expect(clock.sleeperCount == 0)
  }

  @Test func assertionFailureLeavesIdleOrPreservesActiveSession() async throws {
    let model = try activeModel()
    driver.errorToThrow = SleepAssertionError.creationFailed(code: -536_870_212)

    model.activate(preset: .fifteenMinutes)
    #expect(!model.isActive)
    #expect(model.lastError != nil)
    #expect(driver.activeCount == 0)
    #expect(hub.activities.ranked.isEmpty)

    driver.errorToThrow = nil
    model.activate(preset: .thirtyMinutes)
    #expect(model.isActive)
    #expect(model.lastError == nil)
    let originalSession = model.session
    await settle()

    driver.errorToThrow = SleepAssertionError.creationFailed(code: -1)
    model.activate(preset: .oneHour)
    #expect(model.session == originalSession)
    #expect(model.lastError != nil)
    #expect(driver.activeCount == 1)
    #expect(clock.sleeperCount == 1)

    model.preferences.mode = .preventSystemSleep
    #expect(model.session == originalSession)
    #expect(model.preferences.mode == originalSession?.mode)
    #expect(model.lastError != nil)
    #expect(driver.activeCount == 1)
    #expect(clock.sleeperCount == 1)
  }

  @Test func liveActivityOffActionStopsSession() throws {
    let model = try activeModel()
    model.activate(preset: .oneHour)
    let item = try #require(hub.activities.ranked.first)
    #expect(item.activity.action == LiveActivity.Action(title: "Off", commandKey: "keepawake.stop"))

    #expect(hub.performAction(of: item))
    #expect(!model.isActive)
    #expect(driver.activeCount == 0)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func commandsDriveTogglePresetsExtendAndStop() throws {
    let model = try activeModel()
    let start = clock.now

    #expect(hub.commands.perform(ContributionID(plugin: id, key: "keepawake.toggle")))
    #expect(model.isActive)
    #expect(model.session?.preset == .oneHour)

    #expect(hub.commands.perform(ContributionID(plugin: id, key: "keepawake.start.15m")))
    #expect(model.session?.preset == .fifteenMinutes)
    #expect(model.session?.endsAt == start + 900)

    #expect(hub.commands.perform(ContributionID(plugin: id, key: "keepawake.extend.15m")))
    #expect(model.session?.endsAt == start + 1800)

    #expect(hub.commands.perform(ContributionID(plugin: id, key: "keepawake.start.indefinite")))
    #expect(model.session?.preset == .indefinite)
    #expect(!commandKeys.contains("keepawake.extend.15m"))

    #expect(hub.commands.perform(ContributionID(plugin: id, key: "keepawake.stop")))
    #expect(!model.isActive)
    #expect(driver.activeCount == 0)
  }

  @Test func disablingReleasesAssertionSynchronouslyAndFreesModel() async throws {
    weak var model: KeepAwakeModel?
    try {
      model = try activeModel()
      model?.activate(preset: .oneHour)
    }()
    await settle()
    #expect(driver.activeCount == 1)
    #expect(clock.sleeperCount == 1)

    hub.plugins.setEnabled(false, for: id)

    // Released synchronously inside stop(), before any awaiting.
    #expect(driver.activeCount == 0)
    #expect(driver.releaseCount == 1)
    #expect(model == nil, "the model must be released")
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandKeys.isEmpty)

    await settle()
    #expect(clock.sleeperCount == 0)
  }

  @Test func disabledPluginInStoreNeverInstantiatesOrAcquires() throws {
    let localDriver = FakeSleepAssertionDriver()
    let localHub = NotchHub(store: InMemoryStore())
    var factoryCalls = 0
    localHub.settings.values = try JSONDecoder().decode(
      NotchSettings.Values.self,
      from: Data(#"{"pluginOverrides": {"\#(id)": false}}"#.utf8)
    )
    try localHub.plugins.register(KeepAwakePlugin.self) { [timeSource] in
      factoryCalls += 1
      return KeepAwakePlugin(driver: localDriver, time: timeSource)
    }

    #expect(factoryCalls == 0)
    #expect(localHub.plugins.activePlugin(id) == nil)
    #expect(localDriver.acquireCount == 0)
  }

  @Test func preferencesSurviveDisableAndFallbackOnCorruptValues() throws {
    let model = try activeModel()
    model.preferences.defaultPreset = .thirtyMinutes
    model.preferences.mode = .preventSystemSleep

    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)

    let reloaded = try activeModel()
    #expect(reloaded.preferences.defaultPreset == .thirtyMinutes)
    #expect(reloaded.preferences.mode == .preventSystemSleep)

    let corruptStore = InMemoryStore()
    corruptStore.setData(
      Data(#"{"defaultPreset": "unknown", "mode": 42}"#.utf8),
      forKey: "plugin.\(id).\(KeepAwakeModel.preferencesKey)"
    )
    let corruptHub = NotchHub(store: corruptStore)
    try corruptHub.plugins.register(KeepAwakePlugin.self) { [driver, timeSource] in
      KeepAwakePlugin(driver: driver, time: timeSource)
    }
    corruptHub.plugins.setEnabled(true, for: id)
    let corruptPlugin = try #require(corruptHub.plugins.activePlugin(id) as? KeepAwakePlugin)
    let corruptModel = try #require(corruptPlugin.model)
    #expect(corruptModel.preferences == KeepAwakePreferences())

    let partialStore = InMemoryStore()
    partialStore.setData(
      Data(#"{"defaultPreset": "fifteenMinutes", "mode": "bogus"}"#.utf8),
      forKey: "plugin.\(id).\(KeepAwakeModel.preferencesKey)"
    )
    let partialHub = NotchHub(store: partialStore)
    try partialHub.plugins.register(KeepAwakePlugin.self) { [driver, timeSource] in
      KeepAwakePlugin(driver: driver, time: timeSource)
    }
    partialHub.plugins.setEnabled(true, for: id)
    let partialPlugin = try #require(partialHub.plugins.activePlugin(id) as? KeepAwakePlugin)
    let partialModel = try #require(partialPlugin.model)
    #expect(partialModel.preferences.defaultPreset == .fifteenMinutes)
    #expect(partialModel.preferences.mode == .preventDisplaySleep)
  }
}
