import Foundation
import PluginMediaCore

/// Strict reading of `GET /v1/me/player/queue`.
///
/// The envelope must be what Spotify documents, or the whole answer is refused. A single entry
/// that is not a playable track or episode is skipped, since the queue may hold local files and
/// unknown kinds.
enum SpotifyQueueParser {
  static let maximumEntries = MediaSession.maximumUpNextCount
  private static let longestText = 200

  private struct Envelope: Decodable {
    let queue: [Entry?]
  }

  private struct Entry: Decodable {
    struct Named: Decodable {
      let name: String?
    }

    let type: String?
    let uri: String?
    let name: String?
    let artists: [Named]?
    let album: Named?
    let show: Named?
    let durationMs: Int?

    enum CodingKeys: String, CodingKey {
      case type, uri, name, artists, album, show
      case durationMs = "duration_ms"
    }
  }

  static func parse(_ data: Data) throws -> [MediaTrack] {
    guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
      throw SpotifyError.malformedResponse
    }
    return envelope.queue.prefix(maximumEntries * 2).compactMap { $0.flatMap(track) }
      .prefix(maximumEntries).map { $0 }
  }

  private static func track(from entry: Entry) -> MediaTrack? {
    guard let type = entry.type, type == "track" || type == "episode",
      let uri = entry.uri, isPlayableURI(uri, type: type),
      let title = clean(entry.name), !title.isEmpty
    else { return nil }
    let artist =
      type == "episode"
      ? clean(entry.show?.name) ?? ""
      : (entry.artists ?? []).compactMap { clean($0.name) }.filter { !$0.isEmpty }
        .prefix(3).joined(separator: ", ")
    return MediaTrack(
      id: uri,
      title: title,
      artist: artist,
      album: type == "episode" ? "" : clean(entry.album?.name) ?? "",
      duration: entry.durationMs.map { TimeInterval($0) / 1000 }
    )
  }

  /// `spotify:track:` or `spotify:episode:` followed by a base-62 identifier.
  static func isPlayableURI(_ uri: String, type: String) -> Bool {
    let prefix = "spotify:\(type):"
    guard uri.hasPrefix(prefix) else { return false }
    let identifier = uri.dropFirst(prefix.count)
    return (1...64).contains(identifier.utf8.count)
      && identifier.utf8.allSatisfy {
        ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
      }
  }

  /// Text for the interface: no control or format characters, no surrounding space, bounded.
  static func clean(_ text: String?) -> String? {
    guard let text else { return nil }
    let scalars = text.unicodeScalars.filter {
      switch $0.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse,
        .unassigned:
        false
      default:
        true
      }
    }
    var result = String(String.UnicodeScalarView(scalars))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if result.count > longestText {
      result = String(result.prefix(longestText)) + "…"
    }
    return result
  }
}
