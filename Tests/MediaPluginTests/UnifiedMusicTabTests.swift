import Foundation
import NotchPluginSDK
import NotchTestSupport
import ProcessSpawn
import Testing

@testable import NotchCore
@testable import PluginAppleMusic
@testable import PluginMediaCore
@testable import PluginSpotify
@testable import PluginYouTubeMusic

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

@MainActor
struct UnifiedMusicTabTests {
  private let store = InMemoryStore()
  private let hub: NotchHub
  private let media: MediaCoordinator
  private let clock = TestClock()

  private let probeID = ProbePlugin.manifest.id
  private let optInID = OptInPlugin.manifest.id
  private let spotifyID = SpotifyPlugin.manifest.id
  private let appleMusicID = AppleMusicPlugin.manifest.id
  private let youtubeMusicID = YouTubeMusicPlugin.manifest.id

  init() {
    hub = NotchHub(store: store)
    hub.host.displays = [.macBook]
    hub.host.pointer = CGPoint(x: 700, y: 500)
    media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
  }

  private func registerMusicPlugins(includePeers: Bool = false) throws {
    if includePeers {
      try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }
    }
    try hub.plugins.register(SpotifyPlugin.self) { [media, clock] in
      SpotifyPlugin(media: media, clock: clock.mediaClock) { FakePlayerBridge() }
    }
    try hub.plugins.register(AppleMusicPlugin.self) { [media, clock] in
      AppleMusicPlugin(media: media, clock: clock.mediaClock) { FakePlayerBridge() }
    }
    try hub.plugins.register(YouTubeMusicPlugin.self) { [media, clock] in
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { StubYouTubeMusicBridge() },
        makeTransport: { StubMediaRemoteTransport() }
      )
    }
    if includePeers {
      try hub.plugins.register(OptInPlugin.self) { OptInPlugin() }
      hub.plugins.setEnabled(true, for: optInID)
    }
  }

  @Test func musicPluginsCollapseIntoOneTabWhileRemainingSeparateEntries() throws {
    try registerMusicPlugins(includePeers: true)

    #expect(hub.plugins.entries.count == 5)
    #expect(
      hub.visibleTabs.map(\.id) == [probeID.rawValue, PluginTabGroup.music.id, optInID.rawValue])

    let musicTab = try #require(hub.visibleTabs.first { $0.id == PluginTabGroup.music.id })
    #expect(musicTab.name == "Music")
    #expect(musicTab.shortName == "Music")
    #expect(musicTab.systemImage == "music.note")
    #expect(musicTab.members.map(\.id) == [spotifyID, appleMusicID, youtubeMusicID])
    #expect(musicTab.primaryPluginID == spotifyID)
    #expect(musicTab.contains(spotifyID))
    #expect(musicTab.contains(appleMusicID))
    #expect(musicTab.contains(youtubeMusicID))
    #expect(!musicTab.contains(probeID))
  }

  @Test func selectPluginStepsOverMusicGroupInOneSwipe() throws {
    try registerMusicPlugins(includePeers: true)
    hub.host.expand()

    #expect(hub.expandedPlugin == probeID)
    #expect(hub.activeTab?.id == probeID.rawValue)

    hub.selectPlugin(offsetBy: 1)
    #expect(hub.activeTab?.id == PluginTabGroup.music.id)
    #expect(hub.expandedPlugin == spotifyID)

    hub.selectPlugin(offsetBy: 1)
    #expect(hub.activeTab?.id == optInID.rawValue)
    #expect(hub.expandedPlugin == optInID)

    // With Apple Music publishing the top activity, swiping back onto Music selects Apple Music.
    hub.activities.publish(.stub("song", priority: .standard), from: appleMusicID, category: .media)
    hub.selectPlugin(offsetBy: -1)
    #expect(hub.activeTab?.id == PluginTabGroup.music.id)
    #expect(hub.expandedPlugin == appleMusicID)

    hub.selectPlugin(offsetBy: -1)
    #expect(hub.activeTab?.id == probeID.rawValue)
    #expect(hub.expandedPlugin == probeID)
  }

  @Test func disablingSelectedMusicPluginFallsBackToSiblingUntilAllAreDisabled() throws {
    try registerMusicPlugins()
    hub.host.selectedPlugin = spotifyID
    #expect(hub.expandedPlugin == spotifyID)
    #expect(hub.activeTab?.id == PluginTabGroup.music.id)

    hub.plugins.setEnabled(false, for: spotifyID)
    #expect(hub.visibleTabs.map(\.id) == [PluginTabGroup.music.id])
    #expect(hub.expandedPlugin == appleMusicID)
    #expect(hub.activeTab?.id == PluginTabGroup.music.id)

    // Top activity among remaining siblings wins when selected member is disabled.
    hub.activities.publish(
      .stub("yt", priority: .standard), from: youtubeMusicID, category: .media)
    #expect(hub.expandedPlugin == youtubeMusicID)

    hub.plugins.setEnabled(false, for: appleMusicID)
    hub.plugins.setEnabled(false, for: youtubeMusicID)
    #expect(hub.visibleTabs.isEmpty)
    #expect(hub.expandedPlugin == nil)
    #expect(hub.activeTab == nil)
  }

  @Test func focusFilterHidingSpotifyKeepsMusicTabAndHidingMediaRemovesIt() throws {
    try registerMusicPlugins()
    hub.host.selectedPlugin = spotifyID

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [spotifyID])
    #expect(hub.visibleTabs.map(\.id) == [PluginTabGroup.music.id])
    #expect(hub.visibleTabs[0].members.map(\.id) == [appleMusicID, youtubeMusicID])
    #expect(hub.expandedPlugin == appleMusicID)

    hub.focusPolicy = FocusFilterPolicy(hiddenCategories: [.media])
    #expect(hub.visibleTabs.isEmpty)
    #expect(hub.expandedPlugin == nil)
    #expect(hub.activeTab == nil)
  }

  @Test func singleEnabledSpotifyPluginStillUsesMusicTabGroup() throws {
    try hub.plugins.register(SpotifyPlugin.self) { [media, clock] in
      SpotifyPlugin(media: media, clock: clock.mediaClock) { FakePlayerBridge() }
    }

    #expect(hub.visibleTabs.count == 1)
    let tab = try #require(hub.visibleTabs.first)
    #expect(tab.id == PluginTabGroup.music.id)
    #expect(tab.name == "Music")
    #expect(tab.shortName == "Music")
    #expect(tab.members.map(\.id) == [spotifyID])
  }

  #if os(macOS)
    @Test func coordinatorRegistersAndClearsStatusViewOnDetach() throws {
      let fixture = SpotifyFixture()
      try fixture.register()
      let source = SpotifyFixture.source
      #expect(fixture.media.statusView(for: source) != nil)
      #expect(fixture.media.statusView(for: MediaSource.ID("apple-music")) == nil)

      let host = NSHostingController(rootView: NowPlayingView(media: fixture.media, home: source))
      let size = host.sizeThatFits(in: CGSize(width: 608, height: 192))
      #expect(size.width > 0)
      #expect(size.height > 0)

      fixture.media.setStatusView(nil, for: source)
      #expect(fixture.media.statusView(for: source) == nil)

      fixture.media.setStatusView({ AnyView(Text("Queue status")) }, for: source)
      #expect(fixture.media.statusView(for: source) != nil)

      fixture.media.detach(source)
      #expect(fixture.media.statusView(for: source) == nil)
    }
  #endif
}

@MainActor
private final class StubYouTubeMusicBridge: YouTubeMusicBridge {
  func runningBrowsers() -> [YouTubeMusicBrowser] { [] }
  func startObserving(_ onEvent: @escaping @MainActor (YouTubeMusicBrowserEvent) -> Void) {}
  func stopObserving() {}
  func automationAccess(
    for browser: YouTubeMusicBrowser,
    askingUser: Bool
  ) async -> AutomationAccess { .granted }
  func run(_ script: YouTubeMusicCommandScript) async throws -> String { #"{"status":"noTab"}"# }
  func openYouTubeMusic(in browser: YouTubeMusicBrowser?) async throws {}
}

@MainActor
private final class StubMediaRemoteTransport: MediaRemoteAdapterTransport {
  func startStream(
    configuration: MediaRemoteAdapterConfiguration,
    onEvent: @escaping @MainActor (MediaRemoteAdapterStreamEvent) -> Void
  ) throws {}
  func runCommand(
    configuration: MediaRemoteAdapterConfiguration,
    arguments: [String]
  ) async throws -> BoundedSubprocess.Result {
    BoundedSubprocess.Result(status: 0, output: "", errorOutput: "")
  }
  func stopAllSynchronously() {}
}
