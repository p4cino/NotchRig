import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginMediaCore
import Testing

@testable import NotchPluginSDK
@testable import PluginAudioWaveform

@MainActor
struct AudioWaveformPluginTests {
  private let fixture = WaveformFixture()
  private var recorder: TapRecorder { fixture.recorder }
  private var clock: TestClock { fixture.clock }
  private let teardown: [TapEvent] = [.stopIO, .destroyAggregate, .destroyTap]

  private var storedPreference: Data? {
    fixture.store.storage["plugin.dev.notchrig.audio-waveform.preferences"]
  }

  /// Everything the waveform plugin has put in the compact notch or the Command Palette. The
  /// player's own contributions are not its business.
  private var publishers: [String] {
    let id = AudioWaveformPlugin.manifest.id
    return fixture.hub.activities.ranked.filter { $0.id.plugin == id }.map(\.activity.key)
      + fixture.hub.commands.search("").filter { $0.id.plugin == id }.map(\.command.title)
  }

  /// One 30 fps frame of the loop.
  private func frame(_ count: Int = 1) async {
    for _ in 0..<count {
      await clock.advance(by: WaveformModel.frameInterval)
    }
  }

  // MARK: Manifest

  @Test func manifestIsDisabledByDefaultAndDeclaresAudioCapture() {
    let manifest = AudioWaveformPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchrig.audio-waveform"))
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .audio)
    #expect(manifest.permissions == [.audioCapture])
    #expect(manifest.category == .media)
    #expect(manifest.shortName.count <= 6)
  }

  // MARK: Idle

  @Test func startCreatesNothing() throws {
    try fixture.register()
    let model = try fixture.model

    #expect(model.phase == .notConnected)
    #expect(recorder.events.isEmpty)
    #expect(fixture.routes.observeCount == 0)
    #expect(fixture.access.calls == 0)
    #expect(clock.sleeperCount == 0)
    #expect(!model.hasSession)
  }

  @Test func startRunsNoTaskAndShowsNoPrompt() {
    let context = PluginContext(
      manifest: AudioWaveformPlugin.manifest, host: SilentHost(), store: InMemoryStore())
    let model = WaveformModel(
      context: context, media: fixture.media, services: fixture.services,
      clock: clock.mediaClock)
    model.begin()
    model.setVisible(true)

    #expect(context.runningTaskCount == 0)
    #expect(fixture.access.calls == 0)
    #expect(recorder.events.isEmpty)
  }

  @Test func neverConnectedPublishesNoActivityAndNoCommand() async throws {
    try fixture.register()
    let model = try fixture.model
    await fixture.play()
    model.setVisible(true)
    await settle()

    #expect(publishers.isEmpty)
    #expect(model.phase == .notConnected)
    #expect(recorder.backendsMade == 0)
  }

  @Test func connectedAndPlayingButHiddenCreatesNothing() async throws {
    try fixture.register()
    await fixture.play()
    try await fixture.connect()
    let model = try fixture.model

    #expect(model.isConnected)
    #expect(model.phase == .hidden)
    #expect(recorder.backendsMade == 0)
    #expect(fixture.routes.observeCount == 0)
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Connect

  @Test func connectGrantedPersistsAndStartsOnceVisibleAndPlaying() async throws {
    try fixture.register()
    let model = try fixture.model
    await fixture.play()
    model.setVisible(true)

    model.connect()
    await settle()
    #expect(model.phase == .connecting)
    #expect(fixture.access.calls == 1)
    #expect(recorder.backendsMade == 0, "the prompt alone creates no session")

    fixture.access.resolve(true)
    await settle()
    #expect(model.isConnected)
    #expect(storedPreference != nil)
    #expect(model.phase == .capturing)
    #expect(recorder.backendsMade == 1)
    #expect(fixture.routes.observeCount == 1)
  }

  @Test func connectWhilePausedPersistsButDoesNotStart() async throws {
    try fixture.register()
    let model = try fixture.model
    await fixture.pause()
    model.setVisible(true)
    try await fixture.connect()

    #expect(model.isConnected)
    #expect(model.phase == .paused)
    #expect(recorder.backendsMade == 0)
    #expect(fixture.routes.observeCount == 0)
  }

  @Test func connectThatCannotBuildThePipelineSavesNothing() async throws {
    try fixture.register()
    try await fixture.connect(answering: false)
    let model = try fixture.model

    #expect(!model.isConnected)
    #expect(model.connectFailed)
    #expect(model.phase == .notConnected)
    #expect(storedPreference == nil)
    #expect(recorder.backendsMade == 0)
  }

  @Test func connectWhilePluginIsDisabledMidPromptSavesAndStartsNothing() async throws {
    try fixture.register()
    let model = try fixture.model
    await fixture.play()
    model.setVisible(true)
    model.connect()
    await settle()
    #expect(fixture.access.calls == 1)

    fixture.hub.plugins.setEnabled(false, for: AudioWaveformPlugin.manifest.id)
    fixture.access.resolve(true)
    await settle()

    #expect(storedPreference == nil)
    #expect(recorder.backendsMade == 0)
    #expect(fixture.routes.observeCount == 0)
    #expect(!model.isConnected)
  }

  @Test func aSecondConnectWhilePromptingIsIgnored() async throws {
    try fixture.register()
    let model = try fixture.model
    model.connect()
    model.connect()
    await settle()
    model.connect()
    await settle()
    #expect(fixture.access.calls == 1)

    fixture.access.resolve(true)
    await settle()
    model.connect()
    await settle()
    #expect(fixture.access.calls == 1, "already connected")
  }

  @Test func theChoiceSurvivesARestartButStillCreatesNothing() async throws {
    try fixture.register()
    try await fixture.connect()

    let second = WaveformFixture(store: fixture.store)
    try second.register()
    let model = try second.model
    #expect(model.isConnected)
    #expect(model.phase == .hidden)
    #expect(second.recorder.backendsMade == 0)
    #expect(second.access.calls == 0)
  }

  @Test func aChoiceMadeInAnotherBuildIsAskedAgain() async throws {
    try fixture.register()
    try await fixture.connect()

    let updated = WaveformFixture(store: fixture.store, buildIdentity: "build-2")
    try updated.register()
    await updated.play()
    let model = try updated.model
    model.setVisible(true)
    await settle()
    #expect(!model.isConnected)
    #expect(model.phase == .notConnected)
    #expect(updated.recorder.backendsMade == 0, "no tap, so no system prompt")
    #expect(updated.access.calls == 0)
  }

  @Test func aSavedChoiceWithoutABuildIsAskedAgain() async throws {
    fixture.store.setData(
      Data(#"{"isConnected":true}"#.utf8),
      forKey: "plugin.dev.notchrig.audio-waveform.preferences")
    try fixture.register()
    let model = try fixture.model
    #expect(!model.isConnected)
    #expect(model.phase == .notConnected)
  }

  @Test func disconnectStopsAtOnceAndForgetsTheChoice() async throws {
    let model = try await fixture.capture()
    recorder.clear()

    model.disconnect()

    #expect(recorder.events == [.routeCancelled] + teardown)
    #expect(!model.isConnected)
    #expect(model.phase == .notConnected)
    let second = WaveformFixture(store: fixture.store)
    try second.register()
    #expect(try !second.model.isConnected)
  }

  // MARK: Gate

  @Test func capturingStartsATapAndALoop() async throws {
    let model = try await fixture.capture()
    #expect(model.phase == .capturing)
    #expect(
      recorder.events.filter { $0 != .routeObserved } == [
        .makeBackend, .createTap, .readFormat, .createAggregate, .startIO,
      ])
    #expect(clock.sleeperCount == 1, "the frame loop")
  }

  @Test func hidingStopsEverythingImmediately() async throws {
    let model = try await fixture.capture()
    recorder.clear()

    model.setVisible(false)
    await settle()

    #expect(recorder.events == [.routeCancelled] + teardown)
    #expect(model.phase == .hidden)
    #expect(clock.sleeperCount == 0)
    #expect(fixture.routes.activeObservations == 0)
  }

  @Test func pausingStopsTheTapAfterTheGracePeriod() async throws {
    let model = try await fixture.capture()
    recorder.clear()

    await fixture.pause()
    #expect(recorder.events.isEmpty)
    #expect(model.phase == .capturing)

    await clock.advance(by: 1.4)
    #expect(recorder.events.isEmpty)

    await clock.advance(by: 0.2)
    #expect(recorder.events == [.routeCancelled] + teardown)
    #expect(model.phase == .paused)
    #expect(!model.hasSession)
    await settle()
    // Only the media coordinator's timer for the paused track is left: neither the loop nor the
    // grace timer of the waveform.
    #expect(clock.sleeperCount == 1)
  }

  @Test func resumingWithinTheGraceKeepsTheSameTap() async throws {
    let model = try await fixture.capture()
    recorder.clear()

    await fixture.pause()
    await clock.advance(by: 1.0)
    await fixture.play()
    await clock.advance(by: 5)

    #expect(recorder.events.isEmpty)
    #expect(model.phase == .capturing)
    #expect(model.hasSession)
  }

  @Test func resumingAfterTheGraceStartsANewSessionWithAFreshReader() async throws {
    let model = try await fixture.capture()
    let first = try #require(recorder.rings.first)
    first.write(frameCount: 800) { _ in 0.5 }
    await frame()
    #expect((model.levels.last ?? 0) > 0)

    await fixture.pause()
    await clock.advance(by: 2)
    #expect(!model.hasSession)
    #expect(model.levels.allSatisfy { $0 == 0 })

    await fixture.play()
    #expect(model.phase == .capturing)
    #expect(recorder.backendsMade == 2)
    let second = try #require(recorder.rings.last)
    #expect(second !== first)
    // Nothing of the old session is replayed: the new meter starts flat.
    await frame()
    #expect(model.levels.allSatisfy { $0 == 0 })
    second.write(frameCount: 800) { _ in 0.5 }
    await frame()
    #expect((model.levels.last ?? 0) > 0)
  }

  @Test func withoutAKnownPlayerTheViewDecides() async throws {
    try fixture.register(withPlayer: false)
    let model = try fixture.model
    try await fixture.connect()
    model.setVisible(true)
    await settle()

    #expect(model.phase == .capturing)
    #expect(recorder.backendsMade == 1)
    // Playback is unknown, so silence is not reported as a problem.
    await frame(130)
    #expect(!model.showsSilenceHint)
  }

  @Test func aFailedStartShowsTheFailureAndRetriesOnTheNextVisit() async throws {
    try fixture.register()
    let model = try fixture.model
    await fixture.play()
    try await fixture.connect()
    recorder.failing = .startIO

    model.setVisible(true)
    await settle()
    #expect(model.phase == .failed(.startFailed(-3)))
    #expect(recorder.teardown == teardown)
    #expect(clock.sleeperCount == 0, "no loop without a tap")

    recorder.failing = nil
    model.setVisible(false)
    model.setVisible(true)
    await settle()
    #expect(model.phase == .capturing)
  }

  // MARK: Frame loop

  @Test func theLoopFeedsRealSamplesIntoTheLevels() async throws {
    let model = try await fixture.capture()
    #expect(model.levels.allSatisfy { $0 == 0 })

    let ring = try #require(recorder.rings.first)
    ring.write(frameCount: 1_600) { _ in 0.5 }
    await frame()

    let level = try #require(model.levels.last)
    #expect(level > 0.3)
    #expect(model.levels.dropLast().allSatisfy { $0 == 0 })

    await frame(80)
    #expect(model.levels.allSatisfy { $0 == 0 }, "silence settles to a flat row")
  }

  @Test func theLoopEndsWhenTheViewDisappearsAndNeverRunsOtherwise() async throws {
    try fixture.register()
    let model = try fixture.model
    await fixture.play()
    #expect(clock.sleeperCount == 0)
    try await fixture.connect()
    #expect(clock.sleeperCount == 0)

    model.setVisible(true)
    await settle()
    #expect(clock.sleeperCount == 1)

    model.setVisible(false)
    await settle()
    #expect(clock.sleeperCount == 0)
    await clock.advance(by: 10)
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Silence hint

  @Test func playingWithOnlyZerosShowsTheHintAfterAboutThreeSeconds() async throws {
    let model = try await fixture.capture()

    await frame(89)
    #expect(!model.showsSilenceHint)
    await frame(2)
    #expect(model.showsSilenceHint)
    #expect(model.phase == .capturing)
    #expect(model.levels.allSatisfy { $0 == 0 }, "the levels stay real, and flat")

    // Any real sample clears it.
    let ring = try #require(recorder.rings.first)
    ring.write(frameCount: 480) { _ in 0.1 }
    await frame()
    #expect(!model.showsSilenceHint)
  }

  @Test func openSettingsGoesToTheAudioCapturePane() async throws {
    let model = try await fixture.capture()
    model.openPrivacySettings()
    #expect(
      fixture.opened.urls.map(\.absoluteString)
        == ["x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"])
  }

  // MARK: Output route

  @Test func aBurstOfRouteChangesRestartsOnceAfterTheyStop() async throws {
    let model = try await fixture.capture()
    recorder.clear()

    for _ in 0..<3 {
      fixture.routes.fire()
      await clock.advance(by: 0.1)
    }
    #expect(recorder.events.isEmpty, "still inside the quiet period")

    await clock.advance(by: 0.3)
    #expect(
      recorder.events == teardown + [
        .makeBackend, .createTap, .readFormat, .createAggregate, .startIO,
      ])
    #expect(model.phase == .capturing)
    #expect(fixture.routes.observeCount == 1, "the observer is kept across the restart")
    #expect(recorder.rings.count == 2)
  }

  @Test func aFailedRestartKeepsTheObserverSoALaterChangeRetries() async throws {
    let model = try await fixture.capture()
    recorder.failing = .createTap

    fixture.routes.fire()
    await clock.advance(by: 0.3)
    #expect(model.phase == .failed(.createTapFailed(-1)))
    #expect(!model.hasSession)
    #expect(fixture.routes.activeObservations == 1)

    recorder.failing = nil
    fixture.routes.fire()
    await clock.advance(by: 0.3)
    #expect(model.phase == .capturing)
    #expect(model.hasSession)
  }

  @Test func aRouteChangeDuringTheGraceRestartsTheTapWhenPlaybackResumes() async throws {
    let model = try await fixture.capture()
    await fixture.pause()
    await clock.advance(by: 0.5)
    fixture.routes.fire()
    await clock.advance(by: 0.3)
    recorder.clear()
    #expect(model.hasSession, "paused, but still inside the grace period")

    await fixture.play()
    #expect(
      recorder.events == teardown + [
        .makeBackend, .createTap, .readFormat, .createAggregate, .startIO,
      ])
    #expect(model.phase == .capturing)
  }

  @Test func routeChangesWhilePausedPastTheGraceDoNothing() async throws {
    _ = try await fixture.capture()
    await fixture.pause()
    await clock.advance(by: 2)
    recorder.clear()

    fixture.routes.fire()
    await clock.advance(by: 1)
    #expect(recorder.events.isEmpty)
  }

  // MARK: Stop

  @Test func stopTearsDownInOrderAndNothingArrivesAfterIt() async throws {
    let model = try await fixture.capture()
    recorder.clear()

    fixture.hub.plugins.setEnabled(false, for: AudioWaveformPlugin.manifest.id)
    #expect(recorder.events == [.routeCancelled] + teardown)
    #expect(!model.hasSession)
    await settle()
    #expect(clock.sleeperCount == 0)
    let events = recorder.events

    fixture.routes.fire()
    model.setVisible(false)
    model.setVisible(true)
    model.connect()
    model.disconnect()
    await fixture.play()
    await fixture.pause()
    await clock.advance(by: 10)

    #expect(recorder.events == events)
    #expect(fixture.routes.observeCount == 1)
    #expect(fixture.access.calls == 1)
    #expect(publishers.isEmpty)
  }

  @Test func stopDuringTheGraceTearsDownOnce() async throws {
    _ = try await fixture.capture()
    await fixture.pause()
    recorder.clear()

    fixture.hub.plugins.setEnabled(false, for: AudioWaveformPlugin.manifest.id)
    await clock.advance(by: 5)
    #expect(recorder.events == [.routeCancelled] + teardown)
  }

  @Test func stopWithoutASessionReleasesNothingElse() throws {
    try fixture.register()
    fixture.hub.plugins.setEnabled(false, for: AudioWaveformPlugin.manifest.id)
    #expect(recorder.events.isEmpty)
  }
}

/// Accepts everything a plugin publishes.
@MainActor
private final class SilentHost: PluginHost {
  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
}
