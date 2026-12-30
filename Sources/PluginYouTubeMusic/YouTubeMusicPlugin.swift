import NotchPluginSDK
import PluginMediaCore

#if os(macOS)
  import SwiftUI
#endif

/// Lifecycle hook for the optional floating mini-player so unit tests can verify deterministic
/// start/stop without instantiating AppKit panels.
@MainActor
public protocol MiniPlayerControlling: AnyObject {
  func start()
  func close()
}

/// Shows and controls YouTube Music in the user's browser, with an optional
/// `ungive/mediaremote-adapter` fallback for generic Now Playing sources.
public final class YouTubeMusicPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.youtube-music"),
    name: L10n.string("YouTube Music"),
    shortName: L10n.string("YT Music"),
    summary: L10n.string(
      "Controls YouTube Music in your browser with optional MediaRemote adapter fallback."),
    category: .media,
    systemImage: "play.circle",
    isEnabledByDefault: true,
    permissions: [.automation],
    tabGroup: .music
  )

  private static let spotifySourceID = MediaSource.ID("spotify")
  private static let appleMusicSourceID = MediaSource.ID("apple-music")
  private static let spotifyBundleID = "com.spotify.client"
  private static let appleMusicBundleID = "com.apple.Music"

  public typealias MiniPlayerFactory =
    @MainActor (
      MediaCoordinator,
      MediaSource.ID,
      YouTubeMusicSettings,
      @escaping @MainActor () -> MiniPlayerHostAppearance
    ) -> (any MiniPlayerControlling)?

  private(set) var settings: YouTubeMusicSettings?
  private var primary: YouTubeMusicProvider?
  private var fallback: MediaRemoteAdapterProvider?
  private var composite: YouTubeMusicFallbackProvider?
  private var miniPlayer: (any MiniPlayerControlling)?
  private var isFallbackSuspended = false

  private let media: MediaCoordinator
  private let clock: MediaClock
  private let makeBridge: @MainActor () -> any YouTubeMusicBridge
  private let makeTransport: @MainActor () -> any MediaRemoteAdapterTransport
  private let makeMiniPlayer: MiniPlayerFactory
  private let hostAppearance: @MainActor () -> MiniPlayerHostAppearance
  private let perlPath: String
  private let fileManager: FileManager

  init(
    media: MediaCoordinator,
    clock: MediaClock,
    perlPath: String = MediaRemoteAdapterConfiguration.defaultPerlPath,
    fileManager: FileManager = .default,
    makeBridge: @escaping @MainActor () -> any YouTubeMusicBridge,
    makeTransport: @escaping @MainActor () -> any MediaRemoteAdapterTransport,
    makeMiniPlayer: @escaping MiniPlayerFactory = { _, _, _, _ in nil },
    hostAppearance: @escaping @MainActor () -> MiniPlayerHostAppearance = {
      MiniPlayerHostAppearance()
    }
  ) {
    self.media = media
    self.clock = clock
    self.perlPath = perlPath
    self.fileManager = fileManager
    self.makeBridge = makeBridge
    self.makeTransport = makeTransport
    self.makeMiniPlayer = makeMiniPlayer
    self.hostAppearance = hostAppearance
  }

  public func start(context: PluginContext) {
    let settings = YouTubeMusicSettings(context: context)
    self.settings = settings
    isFallbackSuspended = false

    let primary = YouTubeMusicProvider(
      bridge: makeBridge(),
      context: context,
      clock: clock,
      browserPreference: settings.values.browserPreference
    )
    let fallback = MediaRemoteAdapterProvider(
      context: context,
      transport: makeTransport(),
      clock: clock,
      scriptPath: settings.values.mediaRemoteScriptPath,
      frameworkPath: settings.values.mediaRemoteFrameworkPath,
      perlPath: perlPath,
      fileManager: fileManager,
      ignoredBundleIdentifiers: { [weak media] in
        var ignored: Set<String> = []
        if media?.session(Self.spotifySourceID) != nil {
          ignored.insert(Self.spotifyBundleID)
        }
        if media?.session(Self.appleMusicSourceID) != nil {
          ignored.insert(Self.appleMusicBundleID)
        }
        return ignored
      },
      onStatusChange: { [weak self, weak settings] status in
        guard let self, let settings else { return }
        if !settings.values.isMediaRemoteFallbackEnabled {
          settings.adapterStatus = .disabled
        } else if self.isFallbackSuspended {
          settings.adapterStatus = .waitingForMedia
        } else {
          settings.adapterStatus = status
        }
      }
    )
    let composite = YouTubeMusicFallbackProvider(
      primary: primary,
      fallback: fallback,
      isFallbackEnabled: settings.values.isMediaRemoteFallbackEnabled,
      onFallbackSuspendedChange: { [weak self, weak settings, weak fallback] suspended in
        guard let self, let settings else { return }
        self.isFallbackSuspended = suspended
        if !settings.values.isMediaRemoteFallbackEnabled {
          settings.adapterStatus = .disabled
        } else if suspended {
          settings.adapterStatus = .waitingForMedia
        } else if let fallback {
          settings.adapterStatus = fallback.status
        }
      }
    )

    self.primary = primary
    self.fallback = fallback
    self.composite = composite

    settings.onChange = { [weak self] new, old in
      guard let self else { return }
      if new.browserPreference != old.browserPreference {
        self.primary?.setBrowserPreference(new.browserPreference)
      }
      if new.mediaRemoteScriptPath != old.mediaRemoteScriptPath
        || new.mediaRemoteFrameworkPath != old.mediaRemoteFrameworkPath
      {
        self.fallback?.reconfigure(
          scriptPath: new.mediaRemoteScriptPath,
          frameworkPath: new.mediaRemoteFrameworkPath
        )
      }
      if new.isMediaRemoteFallbackEnabled != old.isMediaRemoteFallbackEnabled {
        self.composite?.setFallbackEnabled(new.isMediaRemoteFallbackEnabled)
        if !new.isMediaRemoteFallbackEnabled {
          self.settings?.adapterStatus = .disabled
        }
      }
    }

    media.attach(composite, context: context)
    if !settings.values.isMediaRemoteFallbackEnabled {
      settings.adapterStatus = .disabled
    }

    let controller = makeMiniPlayer(
      media,
      YouTubeMusicProvider.defaultSource.id,
      settings,
      hostAppearance
    )
    miniPlayer = controller
    controller?.start()
  }

  public func stop() {
    settings?.onChange = nil
    miniPlayer?.close()
    miniPlayer = nil
    media.detach(YouTubeMusicProvider.defaultSource.id)
    composite = nil
    primary = nil
    fallback = nil
    settings = nil
    isFallbackSuspended = false
  }

  #if os(macOS)
    /// - Parameters:
    ///   - media: Shared by all media plugins.
    ///   - hostAppearance: Mirrors host theme and screen-capture privacy mode without importing
    ///     `NotchCore`.
    public convenience init(
      media: MediaCoordinator,
      hostAppearance: @escaping @MainActor () -> MiniPlayerHostAppearance = {
        MiniPlayerHostAppearance()
      }
    ) {
      self.init(
        media: media,
        clock: .system,
        makeBridge: { MacYouTubeMusicBridge() },
        makeTransport: { ProcessMediaRemoteAdapterTransport() },
        makeMiniPlayer: { media, sourceID, settings, appearance in
          MiniPlayerController(
            media: media,
            sourceID: sourceID,
            settings: settings,
            hostAppearance: appearance
          )
        },
        hostAppearance: hostAppearance
      )
    }

    public func makeExpandedView() -> AnyView? {
      AnyView(NowPlayingView(media: media, home: YouTubeMusicProvider.defaultSource.id))
    }

    public func makeSettingsView() -> AnyView? {
      settings.map { AnyView(YouTubeMusicSettingsView(settings: $0)) }
    }
  #endif
}
