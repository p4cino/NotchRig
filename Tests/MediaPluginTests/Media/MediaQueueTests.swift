import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginMediaCore

@MainActor
private final class MediaQueueFakeHost: PluginHost {
  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
}

/// A source that is not Spotify and still fills the shared "Playing Next" list.
@MainActor
private final class MediaQueueFakeProvider: MediaQueueProvider {
  let source = MediaSource(id: .init("queue-source"), name: "Queue", systemImage: "music.note")
  private(set) var visibility: [Bool] = []
  private(set) var isStopped = false
  var report: (@MainActor ([MediaTrack]) -> Void)?

  func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) { onChange(.idle) }
  func stop() {
    isStopped = true
    report = nil
  }
  func send(_ command: PlaybackCommand) async throws {}
  func observeQueue(onChange: @escaping @MainActor ([MediaTrack]) -> Void) { report = onChange }
  func queueVisibilityDidChange(isVisible: Bool) { visibility.append(isVisible) }
}

@MainActor
struct MediaQueueTests {
  private let host = MediaQueueFakeHost()
  private let media = MediaCoordinator { _ in Data() }

  private func context() -> PluginContext {
    PluginContext(
      manifest: PluginManifest(
        id: PluginID("dev.notchhub.queue-test"), name: "Q", summary: "Q", category: .media,
        systemImage: "music.note"),
      host: host, store: InMemoryStore())
  }

  @Test func anySourceCanFillTheSharedList() {
    let provider = MediaQueueFakeProvider()
    media.attach(provider, context: context())
    #expect(media.session(provider.source.id)?.upNext.isEmpty == true)
    provider.report?([MediaTrack(title: "A"), MediaTrack(title: "B")])
    #expect(media.session(provider.source.id)?.upNext.map(\.title) == ["A", "B"])
    provider.report?([])
    #expect(media.session(provider.source.id)?.upNext.isEmpty == true)
  }

  @Test func theListIsBounded() {
    let provider = MediaQueueFakeProvider()
    media.attach(provider, context: context())
    provider.report?((0..<500).map { MediaTrack(title: "T\($0)") })
    #expect(media.session(provider.source.id)?.upNext.count == MediaSession.maximumUpNextCount)
  }

  @Test func theProviderLearnsWhenTheListIsOnScreen() {
    let provider = MediaQueueFakeProvider()
    media.attach(provider, context: context())
    media.setQueueVisible(true, for: provider.source.id)
    media.setQueueVisible(true, for: provider.source.id)
    media.setQueueVisible(false, for: provider.source.id)
    #expect(provider.visibility == [true, false])
  }

  @Test func aVisibleListIsAnnouncedToAProviderThatAttachesLater() {
    let provider = MediaQueueFakeProvider()
    media.setQueueVisible(true, for: provider.source.id)
    media.attach(provider, context: context())
    #expect(provider.visibility == [true])
  }

  @Test func detachingStopsTheProviderAndDropsTheList() {
    let provider = MediaQueueFakeProvider()
    media.attach(provider, context: context())
    let report = provider.report
    provider.report?([MediaTrack(title: "A")])
    media.detach(provider.source.id)
    #expect(provider.isStopped)
    #expect(media.session(provider.source.id) == nil)
    report?([MediaTrack(title: "late")])
    #expect(media.session(provider.source.id) == nil)
    media.setQueueVisible(true, for: provider.source.id)
    #expect(provider.visibility.isEmpty)
  }

  @Test func aReportFromAReplacedProviderIsIgnored() {
    let first = MediaQueueFakeProvider()
    media.attach(first, context: context())
    let stale = first.report
    let second = MediaQueueFakeProvider()
    media.attach(second, context: context())
    stale?([MediaTrack(title: "stale")])
    #expect(media.session(second.source.id)?.upNext.isEmpty == true)
  }

  @Test func aSourceWithoutAQueueIsUnaffected() {
    let provider = MediaQueueFakeProvider()
    media.attach(provider, context: context())
    media.setQueueVisible(true, for: MediaSource.ID("nobody"))
    #expect(provider.visibility.isEmpty)
  }
}
