import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginPerAppAudio

@MainActor
struct PerAppAudioPluginTests {
  private let spotify = AudioProcessInfo(
    bundleID: "com.spotify.client",
    displayName: "Spotify",
    objectIDs: [101, 102],
    isRunningOutput: true
  )

  private let safari = AudioProcessInfo(
    bundleID: "com.apple.Safari",
    displayName: "Safari",
    objectIDs: [201],
    isRunningOutput: true
  )

  @Test func manifestIsDisabledByDefaultAndDeclaresAudioCapture() {
    let manifest = PerAppAudioPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchhub.per-app-audio"))
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .audio)
    #expect(manifest.permissions == [.audioCapture])
    #expect(manifest.category == .media)
  }

  @Test func disabledPluginIsNeverInstantiated() throws {
    let fixture = PerAppAudioFixture()
    fixture.hub.settings.setEnabled(false, for: PerAppAudioPlugin.manifest.id)
    var instantiated = false
    try fixture.hub.plugins.register(PerAppAudioPlugin.self) { [fixture] in
      instantiated = true
      return PerAppAudioPlugin(services: fixture.services, clock: .system)
    }

    #expect(!instantiated)
    #expect(fixture.plugin == nil)
    #expect(fixture.access.calls == 0)
    #expect(fixture.recorder.events.isEmpty)
    #expect(fixture.processes.activeObservations == 0)
  }

  @Test func startCreatesNoTapsListenersOrPrompts() throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify]
    try fixture.register()
    let model = try fixture.model

    #expect(model.phase == .notConnected)
    #expect(fixture.access.calls == 0)
    #expect(fixture.recorder.events.isEmpty)
    #expect(fixture.processes.activeObservations == 0)
    #expect(fixture.routes.activeObservations == 0)
    #expect(model.activeTapCount == 0)
  }

  @Test func connectPermissionDeniedStaysDisconnected() async throws {
    let fixture = PerAppAudioFixture()
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: false)
    #expect(model.phase == .notConnected)
    #expect(!model.isConnected)
    #expect(model.connectFailed)
    #expect(fixture.processes.activeObservations == 0)
    #expect(fixture.recorder.backendsMade == 0)
  }

  @Test func disablingWhileConnectPromptIsOpenDiscardsGrant() async throws {
    let fixture = PerAppAudioFixture()
    try fixture.register()
    let model = try fixture.model

    model.connect()
    await settle()
    fixture.hub.plugins.setEnabled(false, for: PerAppAudioPlugin.manifest.id)
    fixture.access.resolve(true)
    await settle()

    #expect(fixture.plugin == nil)
    #expect(fixture.processes.activeObservations == 0)
    #expect(fixture.recorder.backendsMade == 0)
  }

  @Test func tapCreatedOnlyWhenAttenuatedOrMutedAndTornDownWhenReset() async throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify, safari]
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    #expect(model.activeTapCount == 0)
    #expect(fixture.recorder.backendsMade == 0)

    // Adjusting Spotify volume creates one tap covering ALL its process object IDs.
    model.setVolume(0.4, for: spotify.bundleID)
    #expect(model.activeTapCount == 1)
    #expect(model.hasActiveTap(for: spotify.bundleID))
    #expect(fixture.recorder.events.contains(.createTap([101, 102])))
    #expect(fixture.exclusions.published.last == [101, 102])

    // Adjusting volume again updates atomic gain state in place without recreating the tap.
    model.setVolume(0.7, for: spotify.bundleID)
    #expect(fixture.recorder.backendsMade == 1)
    let gainState = try #require(fixture.recorder.gainStates.first)
    #expect(abs(gainState.targetGain - 0.7) < 1e-6)

    // Muting Safari creates a second tap.
    model.toggleMute(for: safari.bundleID)
    #expect(model.activeTapCount == 2)
    #expect(model.isMuted(for: safari.bundleID))

    // Returning Spotify to 100% unmuted tears down Spotify's tap cleanly.
    fixture.recorder.clear()
    model.setVolume(1.0, for: spotify.bundleID)
    #expect(model.activeTapCount == 1)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
    #expect(fixture.exclusions.published.last == Set(safari.objectIDs))
  }

  @Test func processQuitTearsDownTapAndPreservesPreferenceAcrossRelaunch() async throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify]
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    model.setVolume(0.3, for: spotify.bundleID)
    #expect(model.activeTapCount == 1)

    // Process exits -> tap torn down, preference kept.
    fixture.recorder.clear()
    fixture.processes.emit([])
    #expect(model.activeTapCount == 0)
    #expect(abs(model.volume(for: spotify.bundleID) - 0.3) < 1e-6)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])

    // Process relaunches with new object ID -> tap automatically restored.
    let relaunched = AudioProcessInfo(
      bundleID: spotify.bundleID, displayName: "Spotify", objectIDs: [305], isRunningOutput: true)
    fixture.processes.emit([relaunched])
    #expect(model.activeTapCount == 1)
    #expect(fixture.recorder.events.contains(.createTap([305])))
  }

  @Test func buildIdentityMismatchResetsConnectionButPreservesAppPreferences() throws {
    let store = InMemoryStore()
    let saved = PerAppAudioPreferences(
      isConnected: true,
      connectedBuild: "old-build",
      appPreferences: [spotify.bundleID: AppVolumePreference(volume: 0.5, isMuted: true)]
    )
    try store.setValue(
      saved, forKey: "plugin.dev.notchhub.per-app-audio.\(PerAppAudioPreferences.key)")

    let fixture = PerAppAudioFixture(store: store, buildIdentity: "new-build")
    fixture.processes.processes = [spotify]
    try fixture.register()
    let model = try fixture.model

    #expect(!model.isConnected)
    #expect(fixture.recorder.backendsMade == 0)
    #expect(fixture.processes.activeObservations == 0)
    // Per-app preferences remain intact!
    #expect(abs(model.volume(for: spotify.bundleID) - 0.5) < 1e-6)
    #expect(model.isMuted(for: spotify.bundleID))
  }

  @Test func disconnectPreservesPreferencesAndReleasesEverything() async throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify]
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    model.setVolume(0.2, for: spotify.bundleID)
    #expect(model.activeTapCount == 1)

    fixture.recorder.clear()
    model.disconnect()
    #expect(!model.isConnected)
    #expect(model.activeTapCount == 0)
    #expect(fixture.processes.activeObservations == 0)
    #expect(fixture.routes.activeObservations == 0)
    #expect(!fixture.exclusions.stopped)
    #expect(fixture.exclusions.published.last == [])
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
    #expect(abs(model.volume(for: spotify.bundleID) - 0.2) < 1e-6)
  }

  @Test func routeChangeDebouncesAndRebuildsActiveTaps() async throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify]
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    model.setVolume(0.5, for: spotify.bundleID)
    #expect(fixture.recorder.backendsMade == 1)

    fixture.recorder.clear()
    fixture.routes.fire()
    await settle()
    // Not rebuilt before settle time.
    #expect(fixture.recorder.backendsMade == 0)

    await fixture.clock.advance(by: PerAppAudioModel.routeSettleTime)
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
    #expect(fixture.recorder.backendsMade == 1)
    #expect(model.activeTapCount == 1)
  }

  @Test func routeChangeRebuildsTapsWithoutPublishingAnEmptyExclusionSetInBetween() async throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify]
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    model.setVolume(0.5, for: spotify.bundleID)
    #expect(fixture.exclusions.published == [Set(spotify.objectIDs)])

    fixture.recorder.clear()
    fixture.routes.fire()
    try await waitUntil { fixture.clock.sleeperCount == 1 }
    await fixture.clock.advance(by: PerAppAudioModel.routeSettleTime)
    try await waitUntil { fixture.recorder.backendsMade == 1 }

    #expect(model.activeTapCount == 1)
    // Each change makes the Equalizer rebuild its own tap, so an empty set between the old taps
    // and the new ones would cost it a second rebuild. The set did not change: nothing is sent.
    #expect(fixture.exclusions.published == [Set(spotify.objectIDs)])
  }

  @Test func routeChangeThatCannotRebuildTheTapReleasesTheExclusionOnce() async throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify]
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    model.setVolume(0.5, for: spotify.bundleID)
    #expect(fixture.exclusions.published == [Set(spotify.objectIDs)])

    // The new output cannot be tapped, so the Equalizer must get the processes back.
    fixture.recorder.setFailure(at: .createAggregate, error: .unsupportedOutputDevice)
    fixture.routes.fire()
    try await waitUntil { fixture.clock.sleeperCount == 1 }
    await fixture.clock.advance(by: PerAppAudioModel.routeSettleTime)
    try await waitUntil { model.isOutputUnsupported }

    #expect(model.activeTapCount == 0)
    #expect(fixture.exclusions.published == [Set(spotify.objectIDs), []])
  }

  @Test func unsupportedDuplexOutputSetsFlagWithoutCrashing() async throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify]
    fixture.recorder.setFailure(at: .createAggregate, error: .unsupportedOutputDevice)
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    model.setVolume(0.5, for: spotify.bundleID)

    #expect(model.activeTapCount == 0)
    #expect(model.isOutputUnsupported)
    #expect(model.tapErrors[spotify.bundleID] == .unsupportedOutputDevice)
  }

  @Test func stopSynchronouslyTearsDownTapsAndObservers() async throws {
    let fixture = PerAppAudioFixture()
    fixture.processes.processes = [spotify]
    try fixture.register()
    let model = try fixture.model

    try await fixture.connect(answering: true)
    model.setVolume(0.4, for: spotify.bundleID)
    fixture.recorder.clear()

    fixture.hub.plugins.setEnabled(false, for: PerAppAudioPlugin.manifest.id)

    #expect(fixture.plugin == nil)
    #expect(fixture.processes.activeObservations == 0)
    #expect(fixture.routes.activeObservations == 0)
    #expect(fixture.exclusions.stopped)
    #expect(fixture.exclusions.published.last == [])
    #expect(fixture.recorder.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
  }
}
