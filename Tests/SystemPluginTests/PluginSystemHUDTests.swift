import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginSystemHUD

@MainActor
private final class FakeSystemHUDProvider: SystemHUDProvider {
  var readCount = 0
  var startCount = 0
  var stopCount = 0
  var isObserving = false
  var onReading: (@MainActor (SystemHUDReading) -> Void)?
  var states: [SystemHUDChannel: ChannelState]
  var setLevelCalls: [(SystemHUDChannel, Double)] = []
  var setMutedCalls: [(SystemHUDChannel, Bool)] = []
  var setLevelResult: (SystemHUDChannel, Double) -> Bool = { _, _ in true }
  var setMutedResult: (SystemHUDChannel, Bool) -> Bool = { _, _ in true }

  init(
    states: [SystemHUDChannel: ChannelState] = [
      .volume: ChannelState(level: 0.5, isMuted: false, isAvailable: true, isWritable: true),
      .displayBrightness: ChannelState(
        level: 0.75, isMuted: false, isAvailable: true, isWritable: false),
      .keyboardBacklight: .unavailable(),
    ]
  ) {
    self.states = states
  }

  func readAll() -> [SystemHUDChannel: ChannelState] {
    readCount += 1
    return states
  }

  func startObserving(_ onReading: @escaping @MainActor (SystemHUDReading) -> Void) {
    startCount += 1
    isObserving = true
    self.onReading = onReading
  }

  func stopObserving() {
    stopCount += 1
    isObserving = false
    onReading = nil
  }

  func setLevel(_ level: Double, for channel: SystemHUDChannel) -> Bool {
    setLevelCalls.append((channel, level))
    guard setLevelResult(channel, level) else { return false }
    var state = states[channel] ?? .unavailable()
    state.level = level
    states[channel] = state
    return true
  }

  func setMuted(_ muted: Bool, for channel: SystemHUDChannel) -> Bool {
    setMutedCalls.append((channel, muted))
    guard setMutedResult(channel, muted) else { return false }
    var state = states[channel] ?? .unavailable()
    state.isMuted = muted
    states[channel] = state
    return true
  }

  func emit(_ reading: SystemHUDReading) {
    onReading?(reading)
  }
}

@MainActor
struct PluginSystemHUDTests {
  private let clock = TestClock()
  private let provider = FakeSystemHUDProvider()
  private let store = InMemoryStore()
  private let id = SystemHUDPlugin.manifest.id
  private let hub: NotchRig

  init() throws {
    hub = NotchRig(store: store)
    let timeSource = SystemHUDTimeSource(
      now: { [clock] in clock.now },
      sleep: { [clock] in try await clock.sleep($0) }
    )
    try hub.plugins.register(SystemHUDPlugin.self) { [provider] in
      SystemHUDPlugin(provider: provider, time: timeSource)
    }
  }

  private func activeModel() throws -> SystemHUDModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? SystemHUDPlugin)
    return try #require(plugin.model)
  }

  private var commandKeys: Set<String> { Set(hub.commands.search("").map(\.id.key)) }

  private func command(key: String) -> PluginCommand? {
    hub.commands.search("").first { $0.id.key == key }?.command
  }

  @Test func manifestDefaultsAndInitialReadIsSilent() throws {
    #expect(SystemHUDPlugin.manifest.isEnabledByDefault)
    #expect(SystemHUDPlugin.manifest.permissions.isEmpty)
    #expect(SystemHUDPlugin.manifest.category == .system)
    #expect(SystemHUDPlugin.manifest.shortName == "HUD")

    let model = try activeModel()
    #expect(provider.readCount == 1)
    #expect(provider.startCount == 1)
    #expect(provider.isObserving)
    #expect(model.state(for: .volume).level == 0.5)
    #expect(model.state(for: .displayBrightness).level == 0.75)
    #expect(!model.state(for: .keyboardBacklight).isAvailable)
    #expect(model.activeOverlay == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
    #expect(commandKeys == ["hud.volume.up", "hud.volume.down", "hud.volume.mute"])
  }

  @Test func readingsPresentTransientTimeSensitiveOverlayAndAutoHide() async throws {
    let model = try activeModel()

    provider.emit(SystemHUDReading(channel: .volume, level: 0.625, isMuted: false))
    #expect(model.activeOverlay?.channel == .volume)
    #expect(model.activeOverlay?.level == 0.625)
    let activity = try #require(hub.activities.ranked.first?.activity)
    #expect(activity.title == "Volume")
    #expect(activity.priority == .timeSensitive)
    #expect(activity.content == .progress(0.625))
    #expect(activity.systemImage == "speaker.wave.2.fill")
    await settle()
    #expect(clock.sleeperCount == 1)

    await clock.advance(by: 1.9)
    #expect(model.activeOverlay != nil)
    #expect(!hub.activities.ranked.isEmpty)

    await clock.advance(by: 0.1)
    #expect(model.activeOverlay == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)

    provider.emit(
      SystemHUDReading(channel: .displayBrightness, level: 0.4, isMuted: false, isWritable: false))
    #expect(hub.activities.ranked.first?.activity.title == "Brightness")
    #expect(hub.activities.ranked.first?.activity.systemImage == "sun.min.fill")
    await clock.advance(by: 2.0)
    #expect(model.activeOverlay == nil)

    provider.emit(
      SystemHUDReading(channel: .keyboardBacklight, level: 0.8, isMuted: false, isWritable: true))
    #expect(hub.activities.ranked.first?.activity.title == "Keyboard")
    #expect(hub.activities.ranked.first?.activity.systemImage == "light.max")
    await clock.advance(by: 2.0)
    #expect(model.activeOverlay == nil)
  }

  @Test func rapidUpdatesCoalesceAndResetDismissTimer() async throws {
    let model = try activeModel()

    provider.emit(SystemHUDReading(channel: .volume, level: 0.6))
    await clock.advance(by: 1.5)
    provider.emit(SystemHUDReading(channel: .volume, level: 0.7))
    await settle()
    #expect(clock.sleeperCount == 1)

    await clock.advance(by: 1.5)
    #expect(model.activeOverlay?.level == 0.7)
    #expect(!hub.activities.ranked.isEmpty)

    await clock.advance(by: 0.5)
    #expect(model.activeOverlay == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func overlaySurvivesSystemClockMovingBack() async throws {
    let model = try activeModel()

    provider.emit(SystemHUDReading(channel: .volume, level: 0.8))
    await clock.advance(by: 1.5)
    clock.setBack(by: 10)
    await clock.advance(by: 10.4)
    #expect(model.activeOverlay != nil)

    await clock.advance(by: 0.1)
    #expect(model.activeOverlay == nil)
    #expect(clock.sleeperCount == 0)
  }

  @Test func switchingChannelsMidOverlayReplacesActiveOverlay() async throws {
    let model = try activeModel()

    provider.emit(SystemHUDReading(channel: .volume, level: 0.3))
    await clock.advance(by: 1.0)
    provider.emit(
      SystemHUDReading(channel: .displayBrightness, level: 0.9, isWritable: false))
    await settle()

    #expect(model.activeOverlay?.channel == .displayBrightness)
    #expect(hub.activities.ranked.count == 1)
    #expect(hub.activities.ranked.first?.activity.title == "Brightness")
    #expect(clock.sleeperCount == 1)

    await clock.advance(by: 1.9)
    #expect(model.activeOverlay?.channel == .displayBrightness)

    await clock.advance(by: 0.1)
    #expect(model.activeOverlay == nil)
  }

  @Test func subEpsilonDuplicateReadingDoesNotTriggerOverlay() throws {
    let model = try activeModel()
    provider.emit(SystemHUDReading(channel: .volume, level: 0.5 + 0.0001))
    #expect(model.activeOverlay == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func steppingVolumeUpUnmutesAndBoundaryStepsStillShowOverlay() throws {
    let model = try activeModel()

    model.toggleMute()
    #expect(model.state(for: .volume).isMuted)
    #expect(provider.setMutedCalls.last?.1 == true)

    model.step(SystemHUDModel.stepSize, for: .volume)
    #expect(!model.state(for: .volume).isMuted)
    #expect(provider.setMutedCalls.last?.1 == false)
    #expect(abs(model.state(for: .volume).level - (0.5 + SystemHUDModel.stepSize)) < 0.0001)
    #expect(model.activeOverlay?.channel == .volume)
    #expect(model.activeOverlay?.isMuted == false)

    model.setLevel(1.0, for: .volume)
    model.dismissOverlay()
    model.step(SystemHUDModel.stepSize, for: .volume)
    #expect(model.state(for: .volume).level == 1.0)
    #expect(model.activeOverlay?.channel == .volume)
    #expect(model.activeOverlay?.level == 1.0)

    model.setLevel(0.0, for: .volume)
    model.dismissOverlay()
    model.step(-SystemHUDModel.stepSize, for: .volume)
    #expect(model.state(for: .volume).level == 0.0)
    #expect(model.activeOverlay?.channel == .volume)
    #expect(model.activeOverlay?.level == 0.0)
  }

  @Test func muteToggleUpdatesCommandTitleAndActivityContent() throws {
    let model = try activeModel()
    #expect(command(key: "hud.volume.mute")?.title == "Mute Volume")

    model.toggleMute()
    #expect(command(key: "hud.volume.mute")?.title == "Unmute Volume")
    #expect(hub.activities.ranked.first?.activity.content == .text("Muted"))
    #expect(hub.activities.ranked.first?.activity.systemImage == "speaker.slash.fill")

    model.toggleMute()
    #expect(command(key: "hud.volume.mute")?.title == "Mute Volume")
    #expect(hub.activities.ranked.first?.activity.content == .progress(0.5))
  }

  @Test func disablingChannelInPreferencesSuppressesAndDismissesOverlay() throws {
    let model = try activeModel()

    provider.emit(SystemHUDReading(channel: .volume, level: 0.7))
    #expect(model.activeOverlay?.channel == .volume)

    model.preferences.showVolumeHUD = false
    #expect(model.activeOverlay == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)

    provider.emit(SystemHUDReading(channel: .volume, level: 0.2))
    #expect(model.activeOverlay == nil)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func dynamicCommandsExposeBrightnessAndKeyboardOnlyWhenWritable() throws {
    #expect(commandKeys == ["hud.volume.up", "hud.volume.down", "hud.volume.mute"])

    provider.emit(
      SystemHUDReading(channel: .displayBrightness, level: 0.75, isWritable: true))
    #expect(
      commandKeys == [
        "hud.volume.up", "hud.volume.down", "hud.volume.mute",
        "hud.brightness.up", "hud.brightness.down",
      ])

    provider.emit(
      SystemHUDReading(channel: .keyboardBacklight, level: 0.5, isWritable: true))
    #expect(
      commandKeys == [
        "hud.volume.up", "hud.volume.down", "hud.volume.mute",
        "hud.brightness.up", "hud.brightness.down",
        "hud.keyboard.up", "hud.keyboard.down",
      ])

    provider.emit(
      SystemHUDReading(
        channel: .keyboardBacklight, level: 0, isAvailable: false, isWritable: false))
    #expect(!commandKeys.contains("hud.keyboard.up"))
    #expect(!commandKeys.contains("hud.keyboard.down"))
  }

  @Test func clampingAndBacklightMathHandleEdgeCases() throws {
    #expect(ChannelState.clamp(.nan) == 0)
    #expect(ChannelState.clamp(.infinity) == 0)
    #expect(ChannelState.clamp(-.infinity) == 0)
    #expect(ChannelState.clamp(-0.5) == 0)
    #expect(ChannelState.clamp(1.5) == 1)

    #expect(SystemHUDMath.parseBacklightLevel(value: 50, min: 0, max: 100) == 0.5)
    #expect(SystemHUDMath.parseBacklightLevel(value: -10, min: 0, max: 100) == 0)
    #expect(SystemHUDMath.parseBacklightLevel(value: 200, min: 0, max: 100) == 1)
    #expect(SystemHUDMath.parseBacklightLevel(value: 50, min: 100, max: 100) == nil)
    #expect(SystemHUDMath.parseBacklightLevel(value: 50, min: 100, max: 0) == nil)
    #expect(SystemHUDMath.parseBacklightLevel(value: .nan, min: 0, max: 100) == nil)
    #expect(SystemHUDMath.parseBacklightLevel(value: 50, min: .infinity, max: 100) == nil)

    let model = try activeModel()
    model.setLevel(.nan, for: .volume)
    #expect(model.state(for: .volume).level == 0)
    model.setLevel(42, for: .volume)
    #expect(model.state(for: .volume).level == 1)
  }

  @Test func disablingPluginStopsEverythingAndIgnoresLateReadings() async throws {
    weak var model: SystemHUDModel?
    let lateEmitter = provider
    try {
      model = try activeModel()
      lateEmitter.emit(SystemHUDReading(channel: .volume, level: 0.8))
    }()
    await settle()
    #expect(clock.sleeperCount == 1)

    hub.plugins.setEnabled(false, for: id)
    await settle()

    #expect(provider.stopCount == 1)
    #expect(!provider.isObserving)
    #expect(clock.sleeperCount == 0)
    #expect(model == nil, "the model must be released")
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandKeys.isEmpty)

    lateEmitter.emit(SystemHUDReading(channel: .volume, level: 0.2))
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func disabledPluginInStoreNeverInstantiatesOrReadsHardware() throws {
    let disabledStore = InMemoryStore()
    disabledStore.setData(
      Data(#"{"pluginOverrides":{"\#(id.rawValue)":false}}"#.utf8),
      forKey: "core.settings"
    )
    let freshHub = NotchRig(store: disabledStore)
    let freshProvider = FakeSystemHUDProvider()
    let timeSource = SystemHUDTimeSource(
      now: { [clock] in clock.now },
      sleep: { [clock] in try await clock.sleep($0) }
    )
    var factoryCalls = 0

    try freshHub.plugins.register(SystemHUDPlugin.self) {
      factoryCalls += 1
      return SystemHUDPlugin(provider: freshProvider, time: timeSource)
    }

    #expect(factoryCalls == 0)
    #expect(freshProvider.readCount == 0)
    #expect(freshProvider.startCount == 0)
    #expect(freshHub.plugins.activePlugin(id) == nil)
  }

  @Test func preferencesSurviveDisableReenableAndHandleCorruptData() throws {
    let model = try activeModel()
    model.preferences.showBrightnessHUD = false
    model.preferences.autoHideSeconds = 4.5

    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)

    let reloaded = try activeModel()
    #expect(!reloaded.preferences.showBrightnessHUD)
    #expect(reloaded.preferences.autoHideSeconds == 4.5)

    // Out-of-range autoHideSeconds clamps.
    let clampedStore = InMemoryStore()
    clampedStore.setData(
      Data(#"{"showVolumeHUD": "nope", "autoHideSeconds": 99}"#.utf8),
      forKey: "plugin.\(id).\(SystemHUDModel.preferencesKey)"
    )
    let clampedHub = NotchRig(store: clampedStore)
    let clampedProvider = FakeSystemHUDProvider()
    try clampedHub.plugins.register(SystemHUDPlugin.self) { [clock] in
      SystemHUDPlugin(
        provider: clampedProvider,
        time: SystemHUDTimeSource(
          now: { clock.now },
          sleep: { try await clock.sleep($0) }
        )
      )
    }
    let clampedModel = try #require(
      (clampedHub.plugins.activePlugin(id) as? SystemHUDPlugin)?.model)
    #expect(clampedModel.preferences.showVolumeHUD)
    #expect(clampedModel.preferences.autoHideSeconds == 10.0)

    // Completely corrupt JSON falls back to defaults.
    let corruptStore = InMemoryStore()
    corruptStore.setData(
      Data("{not valid json".utf8),
      forKey: "plugin.\(id).\(SystemHUDModel.preferencesKey)"
    )
    let corruptHub = NotchRig(store: corruptStore)
    let corruptProvider = FakeSystemHUDProvider()
    try corruptHub.plugins.register(SystemHUDPlugin.self) { [clock] in
      SystemHUDPlugin(
        provider: corruptProvider,
        time: SystemHUDTimeSource(
          now: { clock.now },
          sleep: { try await clock.sleep($0) }
        )
      )
    }
    let corruptModel = try #require(
      (corruptHub.plugins.activePlugin(id) as? SystemHUDPlugin)?.model)
    #expect(corruptModel.preferences == SystemHUDPreferences())

    // Non-finite mutation resets to default.
    corruptModel.preferences.autoHideSeconds = .nan
    #expect(corruptModel.preferences.autoHideSeconds == 2.0)
  }

  @Test func unavailableReadingSuppressesAndDismissesOverlay() throws {
    let model = try activeModel()

    provider.emit(SystemHUDReading(channel: .volume, level: 0.7))
    #expect(model.activeOverlay?.channel == .volume)

    provider.emit(
      SystemHUDReading(channel: .volume, level: 0, isMuted: false, isAvailable: false))
    #expect(model.activeOverlay == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)

    // Another unavailable transition must not show a misleading 0% overlay.
    provider.emit(
      SystemHUDReading(
        channel: .displayBrightness, level: 0.5, isMuted: false, isAvailable: false))
    #expect(model.activeOverlay == nil)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func stepUnmuteRefreshesCommandsEvenWhenSetLevelFails() throws {
    let model = try activeModel()
    model.toggleMute()
    #expect(command(key: "hud.volume.mute")?.title == "Unmute Volume")

    provider.setLevelResult = { _, _ in false }
    model.step(SystemHUDModel.stepSize, for: .volume)

    #expect(!model.state(for: .volume).isMuted)
    #expect(command(key: "hud.volume.mute")?.title == "Mute Volume")
    #expect(model.activeOverlay?.channel == .volume)
    #expect(model.activeOverlay?.isMuted == false)
  }
}
