import NotchPluginSDK
import PluginMediaCore

#if os(macOS)
  import SwiftUI
#endif

/// Shows and controls what Spotify is playing.
public final class SpotifyPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.spotify"),
    name: L10n.string("Spotify"),
    summary: L10n.string(
      "Shows and controls what the Spotify app is playing, and what plays next."),
    category: .media,
    systemImage: "waveform",
    isEnabledByDefault: true,
    permissions: [.automation, .keychain],
    tabGroup: .music
  )

  private(set) var settings: SpotifySettings?
  /// Present only when the plugin was given the services the queue needs.
  private(set) var queue: SpotifyQueueModel?
  private let services: SpotifyServices?
  private let media: MediaCoordinator
  private let player = SpotifyPlayer()
  private let clock: MediaClock
  private let makeBridge: @MainActor () -> any PlayerBridge

  init(
    media: MediaCoordinator,
    clock: MediaClock,
    services: SpotifyServices? = nil,
    makeBridge: @escaping @MainActor () -> any PlayerBridge
  ) {
    self.services = services
    self.media = media
    self.clock = clock
    self.makeBridge = makeBridge
  }

  public func start(context: PluginContext) {
    let settings = SpotifySettings(context: context)
    self.settings = settings
    let scripted = ScriptedPlayerProvider(
      player: player, bridge: makeBridge(), context: context, clock: clock)
    // Creating the model touches neither the network nor the Keychain.
    if let services {
      let model = SpotifyQueueModel(
        context: context, settings: settings, services: services, clock: clock)
      queue = model
      media.attach(SpotifyQueueProvider(player: scripted, model: model), context: context)
      #if os(macOS)
        media.setStatusView(
          { [weak model] in model.map { AnyView(SpotifyQueueStatusView(queue: $0)) } },
          for: player.source.id
        )
      #endif
    } else {
      media.attach(scripted, context: context)
    }
  }

  public func stop() {
    media.detach(player.source.id)
    queue?.stop()
    queue = nil
    settings = nil
  }

  #if os(macOS)
    /// - Parameter media: Shared by all media plugins.
    public convenience init(media: MediaCoordinator) {
      self.init(media: media, clock: .system, services: .system) {
        MacPlayerBridge(
          bundleIdentifier: SpotifyPlayer.bundleIdentifier,
          notificationName: SpotifyPlayer.notificationName)
      }
    }

    public func makeExpandedView() -> AnyView? {
      AnyView(NowPlayingView(media: media, home: player.source.id))
    }

    public func makeSettingsView() -> AnyView? {
      settings.map { AnyView(SpotifySettingsView(settings: $0, queue: queue)) }
    }
  #endif
}
