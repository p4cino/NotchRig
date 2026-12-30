import Foundation
import PluginMediaCore

extension String {
  /// Removes control and invisible formatting characters from untrusted lyrics or metadata.
  ///
  /// Tabs and line breaks (including U+2028/U+2029) become spaces, other control sequences are
  /// dropped, and Unicode formatting scalars (including bidi overrides) are stripped except
  /// ZWJ (`\u{200D}`) and ZWNJ (`\u{200C}`), which compound emoji and Persian or Indic text need.
  var sanitizedLyricText: String {
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(unicodeScalars.count)
    for scalar in unicodeScalars {
      if scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{2028}"
        || scalar == "\u{2029}"
      {
        scalars.append(" ")
        continue
      }
      switch scalar.properties.generalCategory {
      case .control: continue
      case .format where scalar != "\u{200D}" && scalar != "\u{200C}": continue
      default: scalars.append(scalar)
      }
    }
    return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Returns at most `limit` characters, appending `marker` when truncated.
  func truncatedLyric(to limit: Int, marker: String = "…") -> String {
    guard limit > 0 else { return "" }
    guard let end = index(startIndex, offsetBy: limit, limitedBy: endIndex), end < endIndex else {
      return self
    }
    return self[..<end] + marker
  }
}

/// Normalized track metadata sent to LRCLIB and used to key the lyrics cache.
struct LyricsTrackQuery: Hashable, Codable, Sendable {
  let title: String
  let artist: String
  let album: String
  /// Track length rounded to whole positive seconds, if known.
  let durationSeconds: Int?

  init?(
    title: String,
    artist: String = "",
    album: String = "",
    duration: TimeInterval? = nil
  ) {
    let trimmedTitle = title.sanitizedLyricText
    guard !trimmedTitle.isEmpty else { return nil }
    self.title = trimmedTitle
    self.artist = artist.sanitizedLyricText
    self.album = album.sanitizedLyricText
    if let duration, duration.isFinite, duration > 0 {
      let rounded = duration.rounded()
      durationSeconds = rounded >= 1 && rounded < Double(Int.max) ? Int(rounded) : nil
    } else {
      durationSeconds = nil
    }
  }

  init?(track: MediaTrack) {
    self.init(
      title: track.title,
      artist: track.artist,
      album: track.album,
      duration: track.duration
    )
  }

  /// Collision-free canonical key using UTF-8 byte-length prefixes.
  var cacheKey: String {
    let normalizedTitle = title.lowercased()
    let normalizedArtist = artist.lowercased()
    let normalizedAlbum = album.lowercased()
    let duration = durationSeconds.map(String.init) ?? ""
    return "\(normalizedTitle.utf8.count):\(normalizedTitle)"
      + "|\(normalizedArtist.utf8.count):\(normalizedArtist)"
      + "|\(normalizedAlbum.utf8.count):\(normalizedAlbum)"
      + "|\(duration)"
  }
}

/// One timestamped LRC lyric entry. Empty `text` denotes an instrumental break marker.
struct LyricLine: Identifiable, Hashable, Codable, Sendable {
  /// Zero-based index inside the owning `SyncedLyrics.lines` array.
  let id: Int
  /// Non-negative playback time in seconds after applying any LRC `[offset:]`.
  let timestamp: TimeInterval
  /// Sanitized display text. Empty string marks an instrumental break.
  let text: String
}

/// Metadata parsed from LRC header tags.
struct LRCMetadata: Hashable, Codable, Sendable {
  var title: String?
  var artist: String?
  var album: String?
  var author: String?
  var by: String?
  /// Offset from `[offset:]` in milliseconds. Positive shifts lyrics earlier.
  var offsetMilliseconds: Double

  init(
    title: String? = nil,
    artist: String? = nil,
    album: String? = nil,
    author: String? = nil,
    by: String? = nil,
    offsetMilliseconds: Double = 0
  ) {
    self.title = title
    self.artist = artist
    self.album = album
    self.author = author
    self.by = by
    self.offsetMilliseconds = offsetMilliseconds
  }
}

/// Parsed synchronized lyrics with entries sorted ascending by timestamp.
struct SyncedLyrics: Hashable, Codable, Sendable {
  let metadata: LRCMetadata
  let lines: [LyricLine]

  init(metadata: LRCMetadata = LRCMetadata(), lines: [LyricLine]) {
    self.metadata = metadata
    self.lines = lines
  }

  /// Non-empty lines suitable for displaying in a scrollable lyrics list.
  var displayLines: [LyricLine] {
    lines.filter { !$0.text.isEmpty }
  }
}

/// Lyrics payload returned by LRCLIB or loaded from cache.
enum LyricsContent: Hashable, Codable, Sendable {
  case synced(SyncedLyrics)
  case plain([String])
  case instrumental
  case notFound
}

/// Opacities of the Liquid Glass layers of the lyrics overlays, mirrored from the host's "Glass
/// darkness" setting without importing `NotchCore`. The defaults are the look the overlays had
/// before the setting existed.
public struct LyricsHostGlass: Equatable, Sendable {
  public var tintOpacity: Double
  public var scrimTopOpacity: Double
  public var scrimBottomOpacity: Double
  public var edgeOpacity: Double

  /// Nearly opaque black, for Reduce Transparency and Increase Contrast.
  public static let accessible = LyricsHostGlass(
    tintOpacity: 0.36, scrimTopOpacity: 0.92, scrimBottomOpacity: 0.92, edgeOpacity: 0.13)

  public init(
    tintOpacity: Double = 0.36, scrimTopOpacity: Double = 0.5, scrimBottomOpacity: Double = 0.3,
    edgeOpacity: Double = 0.13
  ) {
    self.tintOpacity = tintOpacity
    self.scrimTopOpacity = scrimTopOpacity
    self.scrimBottomOpacity = scrimBottomOpacity
    self.edgeOpacity = edgeOpacity
  }
}

/// Visual surface style for plugin-owned lyrics overlays.
enum LyricsSurfaceStyle: String, CaseIterable, Codable, Sendable {
  case liquidGlass
  case classicBlack
}

/// User preferences persisted under `plugin.dev.notchrig.lyrics.preferences`.
struct LyricsPreferences: Equatable, Codable, Sendable {
  var showsLiveStrip = true
  var showsLiveActivity = true
  var surfaceStyle = LyricsSurfaceStyle.liquidGlass

  init(
    showsLiveStrip: Bool = true,
    showsLiveActivity: Bool = true,
    surfaceStyle: LyricsSurfaceStyle = .liquidGlass
  ) {
    self.showsLiveStrip = showsLiveStrip
    self.showsLiveActivity = showsLiveActivity
    self.surfaceStyle = surfaceStyle
  }

  /// Tolerates missing or unknown fields so preferences survive upgrades.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    showsLiveStrip = read(.showsLiveStrip, or: defaults.showsLiveStrip)
    showsLiveActivity = read(.showsLiveActivity, or: defaults.showsLiveActivity)
    surfaceStyle = read(.surfaceStyle, or: defaults.surfaceStyle)
  }
}

/// Response returned by `LyricsHTTPTransport`.
struct LyricsHTTPResponse: Equatable, Sendable {
  let statusCode: Int
  let data: Data
}

/// Minimal HTTP GET transport replaceable in tests.
protocol LyricsHTTPTransport: Sendable {
  func get(_ url: URL, headers: [String: String]) async throws -> LyricsHTTPResponse
}

/// Errors produced while querying LRCLIB.
enum LRCLIBError: Error, Equatable, Sendable {
  case invalidURL
  case nonHTTPSURL
  case responseTooLarge
  case rateLimited
  case serverError(statusCode: Int)
  case invalidPayload
  case networkFailed

  var userMessage: String {
    switch self {
    case .invalidURL, .nonHTTPSURL:
      L10n.string("Could not build a secure LRCLIB request URL.")
    case .responseTooLarge:
      L10n.string("LRCLIB returned a response that exceeded the size limit.")
    case .rateLimited:
      L10n.string("LRCLIB is temporarily rate-limiting requests. Try again shortly.")
    case .serverError(let statusCode):
      L10n.format("LRCLIB returned an unexpected error (HTTP %lld).", statusCode)
    case .invalidPayload:
      L10n.string("Could not read the lyrics response from LRCLIB.")
    case .networkFailed:
      L10n.string("Could not reach LRCLIB. Check your connection and try again.")
    }
  }
}

/// Decouples pure-Swift `LyricsModel` from macOS AppKit windows and floating panels.
@MainActor
protocol LyricsWindowHooks: AnyObject {
  func updateStrip()
  func setPopOutVisible(_ isVisible: Bool)
  func closeAll()
}
