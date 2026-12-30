import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginMicMute

@MainActor
struct PluginMicMuteTests {
  private let mic = MockMicrophone(state: .live)
  private let hub = NotchRig(store: InMemoryStore())
  private let id = MicMutePlugin.manifest.id

  init() throws {
    try hub.plugins.register(MicMutePlugin.self) { [mic] in MicMutePlugin(control: mic) }
  }

  private func activeModel() throws -> MicMuteModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? MicMutePlugin)
    return try #require(plugin.model)
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }
  private var mutedActivity: LiveActivity? { activities.first { $0.key == "muted" } }
  private var commandTitles: [String] { hub.commands.search("").map(\.command.title) }

  /// A hub whose plugin starts with the given device state.
  private func launch(_ state: MicrophoneState) throws -> (NotchRig, MockMicrophone) {
    let device = MockMicrophone(state: state)
    let launched = NotchRig(store: InMemoryStore())
    try launched.plugins.register(MicMutePlugin.self) { MicMutePlugin(control: device) }
    return (launched, device)
  }

  // MARK: Manifest and permissions

  @Test func manifestIsEnabledByDefaultAndDeclaresNoPermission() {
    let manifest = MicMutePlugin.manifest
    #expect(manifest.id == PluginID("dev.notchrig.mic-mute"))
    #expect(manifest.isEnabledByDefault)
    #expect(manifest.permissions.isEmpty)
    #expect(manifest.shortName.count <= 6)
    #expect(manifest.category == .communication)
  }

  @Test func requestingMicrophoneAccessIsRefused() async throws {
    // A plugin that never declared the permission cannot ask for it, even if it tries.
    let context = PluginContext(
      manifest: MicMutePlugin.manifest, host: NullHost(), store: InMemoryStore())
    var prompted = false
    await #expect(throws: PluginContextError.undeclaredPermission(.microphone)) {
      try await context.requestAccess(to: .microphone) {
        prompted = true
        return true
      }
    }
    #expect(!prompted)
  }

  @Test func changeBetweenFirstReadAndSubscriptionIsNotMissed() throws {
    let device = MockMicrophone(state: .live)
    device.stateAtSubscription = .muted
    let launched = NotchRig(store: InMemoryStore())
    try launched.plugins.register(MicMutePlugin.self) { MicMutePlugin(control: device) }

    #expect(launched.activities.ranked.map(\.activity.key) == ["muted"])
    let model = try #require(
      (launched.plugins.activePlugin(id) as? MicMutePlugin)?.model)
    #expect(model.state == .muted)
  }

  // MARK: Idle and toggling

  @Test func idleLiveShowsOnlyTheMuteCommandAndNoActivity() throws {
    _ = try activeModel()
    #expect(mic.activeObservers == 1)
    #expect(mic.setMutedCalls.isEmpty)
    #expect(activities.isEmpty)
    #expect(commandTitles == ["Mute Microphone"])
    let command = try #require(hub.commands.search("").first)
    #expect(command.id == ContributionID(plugin: id, key: "toggle"))
  }

  @Test func toggleMutesAndPublishesTheMutedActivity() throws {
    let model = try activeModel()
    model.toggle()

    #expect(mic.setMutedCalls == [true])
    #expect(model.state == .muted)
    #expect(
      activities == [
        LiveActivity(
          key: "muted",
          title: "Microphone Muted",
          systemImage: "mic.slash.fill",
          content: .text("Muted"),
          priority: .standard,
          relevantContexts: [.meeting],
          action: LiveActivity.Action(title: "Unmute", commandKey: "toggle")
        )
      ])
    #expect(commandTitles == ["Unmute Microphone"])
  }

  @Test func unmuteButtonOnActivityUnmutes() throws {
    let model = try activeModel()
    model.toggle()
    let item = try #require(hub.activities.ranked.first)

    #expect(hub.performAction(of: item))

    #expect(mic.setMutedCalls == [true, false])
    #expect(model.state == .live)
    #expect(activities.isEmpty)
    #expect(commandTitles == ["Mute Microphone"])
  }

  @Test func unmuteCommandUnmutes() throws {
    let model = try activeModel()
    model.toggle()
    #expect(hub.commands.perform(ContributionID(plugin: id, key: "toggle")))

    #expect(mic.setMutedCalls == [true, false])
    #expect(model.state == .live)
    #expect(activities.isEmpty)
  }

  @Test func rapidTogglingEndsInConsistentState() throws {
    let model = try activeModel()
    for _ in 0..<5 {
      model.toggle()
    }

    #expect(mic.setMutedCalls == [true, false, true, false, true])
    #expect(model.state == .muted)
    #expect(model.lastError == nil)
    #expect(activities.map(\.key) == ["muted"])
    #expect(commandTitles == ["Unmute Microphone"])
  }

  // MARK: External changes

  @Test func externalMuteUpdatesStateActivityAndCommandWithoutSettingMute() throws {
    let model = try activeModel()
    mic.simulateExternalChange(.muted)

    #expect(model.state == .muted)
    #expect(mutedActivity != nil)
    #expect(commandTitles == ["Unmute Microphone"])
    #expect(mic.setMutedCalls.isEmpty)
  }

  @Test func externalUnmuteRemovesActivity() throws {
    let model = try activeModel()
    mic.simulateExternalChange(.muted)
    mic.simulateExternalChange(.live)

    #expect(model.state == .live)
    #expect(activities.isEmpty)
    #expect(commandTitles == ["Mute Microphone"])
    #expect(mic.setMutedCalls.isEmpty)
  }

  @Test func deviceSwitchToUnavailableRemovesCommandAndActivity() throws {
    let model = try activeModel()
    model.toggle()
    mic.simulateExternalChange(.unavailable)

    #expect(model.state == .unavailable)
    #expect(activities.isEmpty)
    #expect(commandTitles.isEmpty)

    model.toggle()
    model.setMuted(false)
    #expect(mic.setMutedCalls == [true])
  }

  @Test func unavailableAtLaunchOffersNothing() throws {
    let (launched, device) = try launch(.unavailable)
    let plugin = try #require(launched.plugins.activePlugin(id) as? MicMutePlugin)
    let model = try #require(plugin.model)

    model.toggle()

    #expect(model.state == .unavailable)
    #expect(launched.activities.ranked.isEmpty)
    #expect(launched.commands.search("").isEmpty)
    #expect(device.setMutedCalls.isEmpty)
  }

  @Test func startingWhileAlreadyMutedShowsActivityImmediately() throws {
    let (launched, device) = try launch(.muted)
    #expect(launched.activities.ranked.map(\.activity.key) == ["muted"])
    #expect(launched.commands.search("").map(\.command.title) == ["Unmute Microphone"])
    #expect(device.setMutedCalls.isEmpty)
  }

  // MARK: Failures

  @Test func failedSetMutedRecordsErrorKeepsRealStateAndClearsOnSuccess() throws {
    let model = try activeModel()
    mic.failure = .failed(-50)
    model.toggle()

    #expect(model.lastError == .failed(-50))
    #expect(model.state == .live)
    #expect(mic.setMutedCalls == [true])
    #expect(activities.isEmpty)
    #expect(commandTitles == ["Mute Microphone"])

    mic.failure = nil
    model.toggle()

    #expect(model.lastError == nil)
    #expect(model.state == .muted)
    #expect(mutedActivity != nil)
  }

  @Test func notSettableFailureIsReported() throws {
    let model = try activeModel()
    mic.failure = .notSettable
    model.setMuted(true)

    #expect(model.lastError == .notSettable)
    #expect(model.state == .live)
  }

  @Test func failedUnmuteKeepsActivityAndReportsError() throws {
    let model = try activeModel()
    model.toggle()
    mic.failure = .failed(-1)
    model.toggle()

    #expect(model.lastError == .failed(-1))
    #expect(model.state == .muted)
    #expect(mutedActivity != nil)
    #expect(commandTitles == ["Unmute Microphone"])
  }

  // MARK: Lifecycle

  @Test func disablingWhileMutedStopsEverything() throws {
    weak var released: MicMuteModel?
    try {
      let model = try activeModel()
      released = model
      model.toggle()
    }()
    #expect(mutedActivity != nil)
    #expect(mic.activeObservers == 1)

    hub.plugins.setEnabled(false, for: id)

    #expect(mic.activeObservers == 0)
    #expect(mic.cancelledObservations == 1)
    #expect(released == nil, "the model must be released")
    #expect(activities.isEmpty)
    #expect(commandTitles.isEmpty)

    mic.simulateExternalChange(.live)
    mic.simulateExternalChange(.muted)
    #expect(activities.isEmpty)
    #expect(commandTitles.isEmpty)
    #expect(mic.setMutedCalls == [true])
  }

  @Test func stoppedModelIgnoresLateCallsAndChangesNothing() throws {
    let model = try activeModel()
    hub.plugins.setEnabled(false, for: id)

    model.toggle()
    model.setMuted(true)
    mic.simulateExternalChange(.muted)
    model.refresh()

    #expect(mic.setMutedCalls.isEmpty)
    #expect(model.state == .live)
    #expect(activities.isEmpty)
    #expect(commandTitles.isEmpty)
  }

  @Test func reEnablingCreatesFreshModelAndResubscribes() throws {
    let first = try activeModel()
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)

    let second = try activeModel()
    #expect(first !== second)
    #expect(mic.activeObservers == 1)
    #expect(commandTitles == ["Mute Microphone"])

    mic.simulateExternalChange(.muted)
    #expect(second.state == .muted)
    #expect(first.state == .live)
  }

  @Test func shutDownIsIdempotent() throws {
    let model = try activeModel()
    model.shutDown()
    model.shutDown()

    #expect(mic.cancelledObservations == 1)
    model.toggle()
    #expect(mic.setMutedCalls.isEmpty)
  }
}

/// Accepts everything a plugin publishes. The tests only need the context's permission checks.
@MainActor
private final class NullHost: PluginHost {
  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
}

/// The pure bookkeeping behind muting a device through its volume.
struct VolumeMuteMemoryTests {
  @Test func mutingSilencesAndUnmutingRestoresTheLevel() {
    var memory = VolumeMuteMemory<Int>()
    #expect(memory.volume(for: 1, muting: true, current: 0.4) == 0)
    #expect(memory.volume(for: 1, muting: false, current: 0) == 0.4)
  }

  @Test func unmutingWithoutRememberedLevelUsesFullVolume() {
    var memory = VolumeMuteMemory<Int>()
    #expect(memory.volume(for: 1, muting: false, current: 0) == 1)
  }

  @Test func redundantRequestsWriteNothingAndKeepTheLevel() {
    var memory = VolumeMuteMemory<Int>()
    #expect(memory.volume(for: 1, muting: true, current: 0.4) == 0)
    #expect(memory.volume(for: 1, muting: true, current: 0) == nil)
    #expect(memory.volume(for: 2, muting: false, current: 0.5) == nil)
    #expect(memory.volume(for: 1, muting: false, current: 0) == 0.4)
  }

  @Test func devicesAreRememberedSeparately() {
    var memory = VolumeMuteMemory<Int>()
    _ = memory.volume(for: 1, muting: true, current: 0.2)
    _ = memory.volume(for: 2, muting: true, current: 0.9)
    #expect(memory.volume(for: 2, muting: false, current: 0) == 0.9)
    #expect(memory.volume(for: 1, muting: false, current: 0) == 0.2)
  }

  @Test func mutingAgainAfterRestoreRemembersTheNewLevel() {
    var memory = VolumeMuteMemory<Int>()
    _ = memory.volume(for: 1, muting: true, current: 0.4)
    _ = memory.volume(for: 1, muting: false, current: 0)
    #expect(memory.volume(for: 1, muting: true, current: 0.7) == 0)
    #expect(memory.volume(for: 1, muting: false, current: 0) == 0.7)
  }
}
