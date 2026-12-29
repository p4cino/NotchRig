import Foundation
import NotchPluginSDK
import Observation

/// Supported browsers for direct YouTube Music tab control via Apple Events.
public enum YouTubeMusicBrowser: String, CaseIterable, Codable, Identifiable, Sendable {
  case safari
  case chrome
  case brave
  case edge
  case arc

  public var id: String { rawValue }

  public var bundleIdentifier: String {
    switch self {
    case .safari: "com.apple.Safari"
    case .chrome: "com.google.Chrome"
    case .brave: "com.brave.Browser"
    case .edge: "com.microsoft.edgemac"
    case .arc: "company.thebrowser.Browser"
    }
  }

  public var displayName: String {
    switch self {
    case .safari: "Safari"
    case .chrome: "Google Chrome"
    case .brave: "Brave"
    case .edge: "Microsoft Edge"
    case .arc: "Arc"
    }
  }

  public var isChromium: Bool {
    self != .safari
  }

  public static func browser(forBundleIdentifier bundleID: String) -> YouTubeMusicBrowser? {
    allCases.first { $0.bundleIdentifier == bundleID }
  }
}

/// Which browser `YouTubeMusicProvider` prefers when multiple are running.
public enum BrowserPreference: String, CaseIterable, Codable, Identifiable, Sendable {
  case automatic
  case safari
  case chrome
  case brave
  case edge
  case arc

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .automatic: L10n.string("Automatic (first running)")
    case .safari: YouTubeMusicBrowser.safari.displayName
    case .chrome: YouTubeMusicBrowser.chrome.displayName
    case .brave: YouTubeMusicBrowser.brave.displayName
    case .edge: YouTubeMusicBrowser.edge.displayName
    case .arc: YouTubeMusicBrowser.arc.displayName
    }
  }

  public var specificBrowser: YouTubeMusicBrowser? {
    switch self {
    case .automatic: nil
    case .safari: .safari
    case .chrome: .chrome
    case .brave: .brave
    case .edge: .edge
    case .arc: .arc
    }
  }
}

/// Screen anchor used by the optional floating mini-player panel.
public enum MiniPlayerEdge: String, CaseIterable, Codable, Identifiable, Sendable {
  case dock
  case bottomLeft
  case bottomRight
  case topLeft
  case topRight

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .dock: L10n.string("Near Dock")
    case .bottomLeft: L10n.string("Bottom Left")
    case .bottomRight: L10n.string("Bottom Right")
    case .topLeft: L10n.string("Top Left")
    case .topRight: L10n.string("Top Right")
    }
  }
}

/// Appearance and screen-capture privacy options mirrored from the host without importing
/// `NotchCore`.
public struct MiniPlayerHostAppearance: Equatable, Sendable {
  public enum Surface: String, Hashable, Sendable {
    case liquidGlass
    case classicBlack
  }

  /// Opacities of the Liquid Glass layers, mirrored from the host's "Glass darkness" setting. The
  /// defaults are the look the mini player had before the setting existed.
  public struct Glass: Equatable, Sendable {
    public var tintOpacity: Double
    public var scrimTopOpacity: Double
    public var scrimBottomOpacity: Double
    public var edgeOpacity: Double

    /// Nearly opaque black, for Reduce Transparency and Increase Contrast.
    public static let accessible = Glass(
      tintOpacity: 0.35, scrimTopOpacity: 0.92, scrimBottomOpacity: 0.92, edgeOpacity: 0.12)

    public init(
      tintOpacity: Double = 0.35, scrimTopOpacity: Double = 0.42,
      scrimBottomOpacity: Double = 0.24, edgeOpacity: Double = 0.12
    ) {
      self.tintOpacity = tintOpacity
      self.scrimTopOpacity = scrimTopOpacity
      self.scrimBottomOpacity = scrimBottomOpacity
      self.edgeOpacity = edgeOpacity
    }
  }

  public var surface: Surface
  public var glass: Glass
  public var isHiddenFromScreenCapture: Bool

  public init(
    surface: Surface = .liquidGlass, glass: Glass = Glass(), isHiddenFromScreenCapture: Bool = false
  ) {
    self.surface = surface
    self.glass = glass
    self.isHiddenFromScreenCapture = isHiddenFromScreenCapture
  }
}

/// User-visible runtime status of the optional `ungive/mediaremote-adapter` fallback.
public enum MediaRemoteAdapterStatus: Equatable, Sendable {
  case disabled
  case notConfigured
  case invalidConfiguration(String)
  case waitingForMedia
  case active(String)
  case failed(String)

  public var summary: String {
    switch self {
    case .disabled: L10n.string("Disabled")
    case .notConfigured: L10n.string("Not configured")
    case .invalidConfiguration(let reason): L10n.format("Invalid path: %@", reason)
    case .waitingForMedia: L10n.string("Ready — waiting for playback")
    case .active(let sourceName): L10n.format("Active (%@)", sourceName)
    case .failed(let reason): L10n.format("Stopped: %@", reason)
    }
  }
}

/// Persisted preferences and transient status for `PluginYouTubeMusic`.
@Observable
@MainActor
public final class YouTubeMusicSettings {
  public struct Values: Equatable, Codable, Sendable {
    public var browserPreference = BrowserPreference.automatic
    public var isMiniPlayerEnabled = false
    public var miniPlayerEdge = MiniPlayerEdge.dock
    public var isMediaRemoteFallbackEnabled = false
    public var mediaRemoteScriptPath = ""
    public var mediaRemoteFrameworkPath = ""

    public init() {}

    /// Falls back field by field so damaged or older preferences keep working.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let defaults = Self()
      func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
        (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
      }
      browserPreference = read(.browserPreference, or: defaults.browserPreference)
      isMiniPlayerEnabled = read(.isMiniPlayerEnabled, or: defaults.isMiniPlayerEnabled)
      miniPlayerEdge = read(.miniPlayerEdge, or: defaults.miniPlayerEdge)
      isMediaRemoteFallbackEnabled = read(
        .isMediaRemoteFallbackEnabled, or: defaults.isMediaRemoteFallbackEnabled)
      mediaRemoteScriptPath = read(.mediaRemoteScriptPath, or: defaults.mediaRemoteScriptPath)
      mediaRemoteFrameworkPath = read(
        .mediaRemoteFrameworkPath, or: defaults.mediaRemoteFrameworkPath)
    }
  }

  public static let storageKey = "settings"

  public var values: Values {
    didSet {
      guard values != oldValue else { return }
      save()
      onChange?(values, oldValue)
    }
  }

  /// Transient status reported by the fallback provider; never persisted.
  public var adapterStatus = MediaRemoteAdapterStatus.disabled

  @ObservationIgnored public var onChange: (@MainActor (Values, Values) -> Void)?
  @ObservationIgnored private let context: PluginContext

  public init(context: PluginContext) {
    self.context = context
    values = context.preference(Values.self, forKey: Self.storageKey) ?? Values()
  }

  private func save() {
    do {
      try context.setPreference(values, forKey: Self.storageKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; ignore its stale write.
    } catch {
      assertionFailure("YouTubeMusicSettings.Values must always be encodable: \(error)")
    }
  }
}
