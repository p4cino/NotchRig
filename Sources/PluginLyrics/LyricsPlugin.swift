import Foundation
import NotchPluginSDK
import PluginMediaCore

#if os(macOS)
  import SwiftUI
#endif

/// Synchronized live lyrics fetched from LRCLIB for the active media track.
public final class LyricsPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.lyrics"),
    name: L10n.string("Lyrics"),
    summary: L10n.string("Synchronized live lyrics for the active track via LRCLIB."),
    category: .media,
    systemImage: "text.quote",
    isEnabledByDefault: false,
    permissions: []
  )

  private(set) var model: LyricsModel?
  private let media: MediaCoordinator
  private let transport: any LyricsHTTPTransport
  private let cacheDirectory: URL?
  private let clock: MediaClock
  private let makeWindowHooks: (@MainActor (LyricsModel) -> any LyricsWindowHooks)?
  private let hostGlass: @MainActor () -> LyricsHostGlass

  init(
    media: MediaCoordinator,
    transport: any LyricsHTTPTransport,
    cacheDirectory: URL?,
    clock: MediaClock,
    makeWindowHooks: (@MainActor (LyricsModel) -> any LyricsWindowHooks)? = nil,
    hostGlass: @escaping @MainActor () -> LyricsHostGlass = { LyricsHostGlass() }
  ) {
    self.media = media
    self.transport = transport
    self.cacheDirectory = cacheDirectory
    self.clock = clock
    self.makeWindowHooks = makeWindowHooks
    self.hostGlass = hostGlass
  }

  public func start(context: PluginContext) {
    let client = LRCLIBClient(transport: transport)
    let cache = LyricsCache(directory: cacheDirectory)
    let model = LyricsModel(
      media: media,
      context: context,
      client: client,
      cache: cache,
      clock: clock,
      hostGlass: hostGlass
    )
    self.model = model
    if let makeWindowHooks {
      model.attachWindowHooks(makeWindowHooks(model))
    }
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    /// - Parameters:
    ///   - media: Shared by all media plugins.
    ///   - hostGlass: Mirrors the host's "Glass darkness" setting for the Liquid Glass overlays,
    ///     without importing `NotchCore`.
    public convenience init(
      media: MediaCoordinator,
      hostGlass: @escaping @MainActor () -> LyricsHostGlass = { LyricsHostGlass() }
    ) {
      let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appending(path: "NotchRig/PluginLyrics", directoryHint: .isDirectory)
      self.init(
        media: media,
        transport: URLSessionLyricsTransport(),
        cacheDirectory: cacheRoot,
        clock: .system,
        makeWindowHooks: { LyricsWindowCoordinator(model: $0) },
        hostGlass: hostGlass
      )
    }

    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(LyricsView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(LyricsSettingsView(model: $0)) }
    }
  #endif
}
