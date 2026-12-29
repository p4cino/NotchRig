import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginAudioWaveform

@Suite("AudioWaveform compact visualizer")
@MainActor
struct CompactVisualizerWaveformTests {
  private let fixture = WaveformFixture()
  private let teardown: [TapEvent] = [.stopIO, .destroyAggregate, .destroyTap]

  private var visualizerActivities: [PublishedActivity] {
    let id = AudioWaveformPlugin.manifest.id
    return fixture.hub.activities.ranked.filter {
      $0.id.plugin == id && $0.activity.key == WaveformModel.compactVisualizerActivityKey
    }
  }

  @Test func defaultsToOffWithZeroActivityAndZeroCapture() async throws {
    try fixture.register()
    let model = try fixture.model
    #expect(model.compactVisualizerMode == .off)

    try await fixture.connect()
    await fixture.play()
    #expect(visualizerActivities.isEmpty)
    #expect(fixture.hub.audioChannels.channelCount == 0)
    #expect(fixture.recorder.backendsMade == 0)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func legacyPreferencesWithoutModeDecodeAsOff() throws {
    let data = Data(#"{"isConnected":true,"connectedBuild":"build-1"}"#.utf8)
    let decoded = try JSONDecoder().decode(WaveformPreferences.self, from: data)
    #expect(decoded.isConnected)
    #expect(decoded.connectedBuild == "build-1")
    #expect(decoded.compactVisualizerMode == .off)
  }

  @Test func decorativeModePublishesAmbientEmptyContextsWithoutCapture() async throws {
    try fixture.register()
    let model = try fixture.model
    try await fixture.connect()

    model.setCompactVisualizerMode(.decorative)
    #expect(visualizerActivities.isEmpty, "hidden until a player is playing")
    #expect(fixture.hub.audioChannels.channelCount == 0)
    #expect(fixture.recorder.backendsMade == 0)

    await fixture.play()
    let item = try #require(visualizerActivities.first)
    #expect(item.activity.priority == .ambient)
    #expect(item.activity.relevantContexts.isEmpty)
    #expect(
      item.activity.content == .audioVisualizer(AudioVisualizerSpec(source: .decorative)))
    #expect(fixture.hub.audioChannels.channelCount == 0)
    #expect(fixture.recorder.backendsMade == 0)
    #expect(fixture.clock.sleeperCount == 0)

    await fixture.pause()
    #expect(visualizerActivities.isEmpty)
    #expect(fixture.recorder.backendsMade == 0)
  }

  @Test func liveModeWithoutConnectPublishesNothingAndCapturesNothing() async throws {
    try fixture.register()
    let model = try fixture.model
    model.setCompactVisualizerMode(.live)
    await fixture.play()

    #expect(visualizerActivities.isEmpty)
    #expect(fixture.hub.audioChannels.channelCount == 0)
    #expect(fixture.recorder.backendsMade == 0)
  }

  @Test func liveModeStreamsToSinkWithoutPerFramePublish() async throws {
    let recorderHost = CountingPluginHost()
    let playerContext = PluginContext(
      manifest: WaveformStubPlayerPlugin.manifest,
      host: CountingPluginHost(),
      store: fixture.store
    )
    fixture.media.attach(fixture.player, context: playerContext)
    defer { fixture.media.detach(fixture.player.source.id) }

    let context = PluginContext(
      manifest: AudioWaveformPlugin.manifest,
      host: recorderHost,
      store: fixture.store
    )
    let model = WaveformModel(
      context: context,
      media: fixture.media,
      services: fixture.services,
      clock: fixture.clock.mediaClock
    )
    model.begin()
    fixture.player.emit(isPlaying: true, at: fixture.clock.now)
    await settle()

    // Connect through access prompt.
    model.connect()
    await settle()
    fixture.access.resolve(true)
    await settle()

    model.setCompactVisualizerMode(.live)
    #expect(recorderHost.published.count == 1)
    let published = try #require(recorderHost.published.first)
    #expect(published.priority == .ambient)
    #expect(published.relevantContexts.isEmpty)
    #expect(
      published.content
        == .audioVisualizer(
          AudioVisualizerSpec(source: .live(channelKey: WaveformModel.compactVisualizerChannelKey))
        )
    )
    #expect(fixture.recorder.backendsMade == 0, "waits for compact slot visibility")

    // Host marks compact slot visible -> starts capture at 20 Hz.
    let callback = try #require(recorderHost.lastCallback)
    callback(true)
    await settle()
    #expect(model.phase == .capturing)
    #expect(fixture.recorder.backendsMade == 1)

    let ring = try #require(fixture.recorder.rings.first)
    let sink = try #require(recorderHost.sink)
    ring.write(frameCount: 1_600) { _ in 0.5 }
    await fixture.clock.advance(by: WaveformModel.compactFrameInterval)
    #expect(sink.load(bar: WaveformModel.compactVisualizerBarCount - 1) > 0.3)

    // Ten more frames must never call publish() again.
    for _ in 0..<10 {
      ring.write(frameCount: 800) { _ in 0.4 }
      await fixture.clock.advance(by: WaveformModel.compactFrameInterval)
    }
    #expect(recorderHost.published.count == 1)

    // Host hides compact slot -> clears sink and tears down tap.
    fixture.recorder.clear()
    callback(false)
    await settle()
    #expect(fixture.recorder.events == [.routeCancelled] + teardown)
    for bar in 0..<AudioLevelSink.maxBars {
      #expect(sink.load(bar: bar) == 0)
    }
  }

  @Test func dualVisibilityKeepsTapAliveUntilBothSurfacesHide() async throws {
    try fixture.register()
    let model = try fixture.model
    try await fixture.connect()
    await fixture.play()
    model.setCompactVisualizerMode(.live)

    let sink = try #require(
      fixture.hub.audioChannels.sink(
        key: WaveformModel.compactVisualizerChannelKey,
        from: AudioWaveformPlugin.manifest.id
      )
    )
    let channelID = ContributionID(
      plugin: AudioWaveformPlugin.manifest.id,
      key: WaveformModel.compactVisualizerChannelKey
    )

    // Both compact and expanded visible -> one tap.
    fixture.hub.audioChannels.updateVisibility([channelID])
    model.setVisible(true)
    await settle()
    #expect(fixture.recorder.backendsMade == 1)
    #expect(model.hasSession)

    // Hide expanded while compact remains visible -> tap stays alive.
    fixture.recorder.clear()
    model.setVisible(false)
    await settle()
    #expect(fixture.recorder.events.isEmpty)
    #expect(model.hasSession)

    // Show expanded and hide compact -> tap stays alive.
    model.setVisible(true)
    fixture.hub.audioChannels.updateVisibility([])
    await settle()
    #expect(fixture.recorder.events.isEmpty)
    #expect(model.hasSession)

    // Hide expanded too -> tap tears down immediately and sink clears.
    model.setVisible(false)
    await settle()
    #expect(fixture.recorder.events == [.routeCancelled] + teardown)
    #expect(!model.hasSession)
    for bar in 0..<AudioLevelSink.maxBars {
      #expect(sink.load(bar: bar) == 0)
    }
  }

  @Test func modePersistsAcrossRestartAndDisablingStopsEverything() async throws {
    try fixture.register()
    let model = try fixture.model
    try await fixture.connect()
    await fixture.play()
    model.setCompactVisualizerMode(.live)

    let channelID = ContributionID(
      plugin: AudioWaveformPlugin.manifest.id,
      key: WaveformModel.compactVisualizerChannelKey
    )
    fixture.hub.audioChannels.updateVisibility([channelID])
    await settle()
    #expect(model.hasSession)

    // Switching to .decorative tears down capture and unregisters channel.
    fixture.recorder.clear()
    model.setCompactVisualizerMode(.decorative)
    await settle()
    #expect(fixture.recorder.events == [.routeCancelled] + teardown)
    #expect(fixture.hub.audioChannels.channelCount == 0)
    #expect(visualizerActivities.count == 1)

    // Reloading reads persisted mode.
    let second = WaveformFixture(store: fixture.store)
    try second.register()
    #expect(try second.model.compactVisualizerMode == .decorative)
    #expect(second.recorder.backendsMade == 0)

    // Switching to .off removes the activity cleanly.
    try second.model.setCompactVisualizerMode(.off)
    let secondActivities = second.hub.activities.ranked.filter {
      $0.id.plugin == AudioWaveformPlugin.manifest.id
    }
    #expect(secondActivities.isEmpty)
  }
}

@MainActor
private final class CountingPluginHost: PluginHost {
  var published: [LiveActivity] = []
  var sink: AudioLevelSink?
  var lastCallback: (@MainActor (Bool) -> Void)?

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    published.append(activity)
  }

  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}

  func registerAudioLevelChannel(
    key: String,
    from plugin: PluginID,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink {
    let sink = AudioLevelSink()
    self.sink = sink
    lastCallback = onVisibilityChanged
    return sink
  }

  func audioLevelSink(key: String, from plugin: PluginID) -> AudioLevelSink? {
    sink
  }

  func unregisterAudioLevelChannel(key: String, from plugin: PluginID) {
    sink?.clear()
    sink = nil
    lastCallback = nil
  }

  func unregisterAllAudioLevelChannels(from plugin: PluginID) {
    sink?.clear()
    sink = nil
    lastCallback = nil
  }
}
