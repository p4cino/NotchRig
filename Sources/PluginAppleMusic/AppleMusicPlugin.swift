import NotchPluginSDK
import PluginMediaCore

#if os(macOS)
  import SwiftUI
#endif

/// Shows and controls what the Music app is playing.
public final class AppleMusicPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.apple-music"),
    name: L10n.string("Apple Music"),
    shortName: L10n.string("Music"),
    summary: L10n.string("Shows and controls what the Music app is playing."),
    category: .media,
    systemImage: "music.note",
    isEnabledByDefault: true,
    permissions: [.automation],
    tabGroup: .music
  )

  private let media: MediaCoordinator
  private let player = AppleMusicPlayer()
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
    let provider = ScriptedPlayerProvider(
      player: player, bridge: makeBridge(), context: context, clock: clock)
    media.attach(provider, context: context)
  }

  public func stop() {
    media.detach(player.source.id)
  }

  #if os(macOS)
    /// - Parameter media: Shared by all media plugins.
    public convenience init(media: MediaCoordinator) {
      self.init(media: media, clock: .system) {
        MacPlayerBridge(
          bundleIdentifier: AppleMusicPlayer.bundleIdentifier,
          notificationName: AppleMusicPlayer.notificationName)
      }
    }

    public func makeExpandedView() -> AnyView? {
      AnyView(NowPlayingView(media: media, home: player.source.id))
    }
  #endif
}
