import NotchPluginSDK
import PluginMediaCore

#if os(macOS)
  import SwiftUI
#endif

/// Shows and controls what Spotify is playing.
public final class SpotifyPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.spotify"),
    name: "Spotify",
    summary: "Shows and controls what the Spotify app is playing.",
    category: .media,
    systemImage: "waveform",
    permissions: [.automation]
  )

  private(set) var settings: SpotifySettings?
  private let media: MediaCoordinator
  private let player = SpotifyPlayer()
  private let clock: MediaClock
  private let makeBridge: @MainActor () -> any PlayerBridge

  init(
    media: MediaCoordinator,
    clock: MediaClock,
    makeBridge: @escaping @MainActor () -> any PlayerBridge
  ) {
    self.media = media
    self.clock = clock
    self.makeBridge = makeBridge
  }

  public func start(context: PluginContext) {
    settings = SpotifySettings(context: context)
    let provider = ScriptedPlayerProvider(
      player: player, bridge: makeBridge(), context: context, clock: clock)
    media.attach(provider, context: context)
  }

  public func stop() {
    media.detach(player.source.id)
    settings = nil
  }

  #if os(macOS)
    /// - Parameter media: Shared by all media plugins.
    public convenience init(media: MediaCoordinator) {
      self.init(media: media, clock: .system) {
        MacPlayerBridge(
          bundleIdentifier: SpotifyPlayer.bundleIdentifier,
          notificationName: SpotifyPlayer.notificationName)
      }
    }

    public func makeExpandedView() -> AnyView? {
      AnyView(NowPlayingView(media: media, home: player.source.id))
    }

    public func makeSettingsView() -> AnyView? {
      settings.map { AnyView(SpotifySettingsView(settings: $0)) }
    }
  #endif
}
