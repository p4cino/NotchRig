import Foundation
import NotchPluginSDK
import NotchTestSupport
import PluginMediaCore
import Testing

@testable import NotchCore
@testable import PluginEqualizer

@MainActor
struct EqualizerPluginTests {
  @Test func manifestIsDisabledByDefaultAndDeclaresAudioCapture() {
    let manifest = EqualizerPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchrig.equalizer"))
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .audio)
    #expect(manifest.permissions == [.audioCapture])
    #expect(manifest.category == .media)
  }

  @Test func disabledPluginIsNeverInstantiated() throws {
    let fixture = EqualizerFixture()
    fixture.hub.settings.setEnabled(false, for: EqualizerPlugin.manifest.id)
    var instantiated = false
    try fixture.hub.plugins.register(EqualizerPlugin.self) { [fixture] in
      instantiated = true
      return EqualizerPlugin(
        media: fixture.media, services: fixture.services, clock: fixture.clock.mediaClock)
    }

    #expect(!instantiated)
    #expect(fixture.plugin == nil)
    #expect(fixture.access.calls == 0)
    #expect(fixture.recorder.events.isEmpty)
    #expect(fixture.calls.activeObservations == 0)
  }

  @Test func startCreatesNoTapCallListenerOrPrompt() throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    #expect(model.phase == .notConnected)
    #expect(!model.hasSession)
    #expect(fixture.access.calls == 0)
    #expect(fixture.recorder.events.isEmpty)
    #expect(fixture.calls.activeObservations == 0)
    #expect(fixture.routes.activeObservations == 0)
    #expect(fixture.excludedProcesses.activeObservations == 0)
  }

  @Test func connectDeniedAndDisableWhileConnectingAreHandledSafely() async throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: false)
    #expect(!model.isConnected)
    #expect(model.connectFailed)
    #expect(fixture.calls.activeObservations == 0)
    #expect(fixture.recorder.backendsMade == 0)

    model.connect()
    await settle()
    fixture.hub.plugins.setEnabled(false, for: EqualizerPlugin.manifest.id)
    fixture.access.resolve(true)
    await settle()

    #expect(fixture.plugin == nil)
    #expect(fixture.recorder.backendsMade == 0)
  }

  @Test func presetSwitchingAndCustomBandEditsUpdateDSPAndPersist() async throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    #expect(model.phase == .active)

    model.selectPreset(.bassBoost)
    #expect(model.activePreset == .bassBoost)
    #expect(model.currentGains == EqualizerPreset.bassBoost.gains)
    let coeffs = model.dsp.currentCoefficients()
    #expect(abs(coeffs[0].magnitudeDB(at: 60, sampleRate: 48_000) - 6.0) < 0.05)

    // Editing a single band seeds from active preset and transitions to `.custom`.
    model.setBandGain(index: 2, db: 20.0)  // clamped to +12 dB
    #expect(model.activePreset == .custom)
    #expect(model.currentGains == [6.0, 4.0, 12.0, 0.0, 1.0])
  }

  @Test func perPlayerPresetBindingSwitchesWhenActiveSourceChanges() async throws {
    let fixture = EqualizerFixture()
    try fixture.register(withPlayers: true)
    let model = try fixture.model

    model.selectPreset(.flat)
    model.setPlayerBinding(sourceID: fixture.spotify.source.id.rawValue, preset: .bassBoost)
    model.setPlayerBinding(sourceID: fixture.appleMusic.source.id.rawValue, preset: .vocal)

    // Selecting Apple Music triggers ActiveSourceObservation asynchronously on next main turn.
    fixture.media.select(fixture.appleMusic.source.id)
    await settle()
    #expect(model.activePreset == .vocal)

    fixture.media.select(fixture.spotify.source.id)
    await settle()
    #expect(model.activePreset == .bassBoost)

    // Removing Spotify binding falls back to default preset (`.flat`).
    model.setPlayerBinding(sourceID: fixture.spotify.source.id.rawValue, preset: nil)
    #expect(model.activePreset == .flat)
  }

  @Test func activeCallImmediatelyBypassesAndRestoresWhenCallEnds() async throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    #expect(model.phase == .active)
    #expect(model.hasSession)

    // Call starts -> immediate teardown in exact order.
    fixture.recorder.clear()
    fixture.calls.emit(true)
    #expect(model.phase == .bypassedForCall)
    #expect(!model.hasSession)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])

    // Call ends -> tap automatically restored (1 backend made since clear()).
    fixture.calls.emit(false)
    #expect(model.phase == .active)
    #expect(model.hasSession)
    #expect(fixture.recorder.backendsMade == 1)
  }

  @Test func autoBypassOffKeepsTapActiveDuringCallAndTogglingOnBypassesImmediately() async throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    model.setAutoBypassCalls(false)
    fixture.calls.emit(true)

    #expect(model.phase == .active)
    #expect(model.hasSession)

    fixture.recorder.clear()
    model.setAutoBypassCalls(true)
    #expect(model.phase == .bypassedForCall)
    #expect(!model.hasSession)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
  }

  @Test func togglingEQOffReleasesTapAndObservers() async throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    #expect(model.hasSession)

    fixture.recorder.clear()
    model.setEnabled(false)
    #expect(model.phase == .disabled)
    #expect(!model.hasSession)
    #expect(fixture.calls.activeObservations == 0)
    #expect(fixture.routes.activeObservations == 0)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
  }

  @Test func routeChangeDebouncesAndRebuildsEQTap() async throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    #expect(fixture.recorder.backendsMade == 1)

    fixture.recorder.clear()
    fixture.routes.fire()
    await settle()
    #expect(fixture.recorder.backendsMade == 0)

    await fixture.clock.advance(by: EqualizerModel.routeSettleTime)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
    #expect(fixture.recorder.backendsMade == 1)
    #expect(model.hasSession)
  }

  @Test func buildIdentityMismatchPreservesPresetsAndBindingsWithoutPrompting() throws {
    let store = InMemoryStore()
    let saved = EqualizerPreferences(
      isConnected: true,
      connectedBuild: "old-build",
      isEnabled: true,
      defaultPreset: .rock,
      customGains: [1, 2, 3, 4, 5],
      playerPresets: ["spotify": .electronic],
      autoBypassCalls: true
    )
    try store.setValue(saved, forKey: "plugin.dev.notchrig.equalizer.\(EqualizerPreferences.key)")

    let fixture = EqualizerFixture(store: store, buildIdentity: "new-build")
    try fixture.register()
    let model = try fixture.model

    #expect(!model.isConnected)
    #expect(!model.hasSession)
    #expect(fixture.recorder.backendsMade == 0)
    #expect(fixture.calls.activeObservations == 0)
    #expect(model.preferences.defaultPreset == .rock)
    #expect(model.preferences.customGains == [1, 2, 3, 4, 5])
    #expect(model.playerBinding(for: "spotify") == .electronic)
  }

  @Test func unsupportedOutputSurfacesCleanFailureState() async throws {
    let fixture = EqualizerFixture()
    fixture.recorder.setFailure(at: .createAggregate, error: .unsupportedOutputDevice)
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    #expect(!model.hasSession)
    #expect(model.phase == .failed(.unsupportedOutputDevice))
  }

  @Test func stopSynchronouslyTearsDownEverything() async throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    #expect(model.hasSession)
    fixture.recorder.clear()

    fixture.hub.plugins.setEnabled(false, for: EqualizerPlugin.manifest.id)
    #expect(fixture.plugin == nil)
    #expect(fixture.calls.activeObservations == 0)
    #expect(fixture.routes.activeObservations == 0)
    #expect(fixture.excludedProcesses.activeObservations == 0)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
  }

  @Test func externallyExcludedProcessesRebuildEQTapAndClearWhenReleased() async throws {
    let fixture = EqualizerFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    #expect(fixture.recorder.events.contains(.createTap([])))
    #expect(model.externallyExcludedProcessCount == 0)

    // Per-App Audio starts tapping Spotify (object IDs 101, 102) -> EQ rebuilds excluding them.
    fixture.recorder.clear()
    fixture.excludedProcesses.emit([102, 101])
    #expect(model.externallyExcludedProcessCount == 2)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
    #expect(fixture.recorder.events.contains(.createTap([101, 102])))

    // Emitting the same set does NOT trigger a redundant rebuild.
    fixture.recorder.clear()
    fixture.excludedProcesses.emit([101, 102])
    #expect(fixture.recorder.backendsMade == 0)

    // Per-App Audio stops / resets -> EQ rebuilds with empty extra exclusion list.
    fixture.excludedProcesses.emit([])
    #expect(model.externallyExcludedProcessCount == 0)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
    #expect(fixture.recorder.events.contains(.createTap([])))
  }
}
