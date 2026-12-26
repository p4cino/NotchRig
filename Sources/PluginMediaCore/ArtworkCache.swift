import Foundation

struct ArtworkKey: Hashable, Sendable {
  let source: MediaSource.ID
  /// The artwork's URL, or the track when only the player can provide the image.
  let reference: String

  /// `nil` for a track without artwork.
  init?(_ snapshot: PlaybackSnapshot) {
    switch snapshot.artwork {
    case .url(let url): reference = url.absoluteString
    case .data, .onDemand: reference = snapshot.track.id
    case nil: return nil
    }
    source = snapshot.source
  }
}

/// Keeps the most recently used covers, limited by count and size.
struct ArtworkCache {
  static let maximumCount = 12
  static let maximumBytes = 24 * 1024 * 1024

  /// Least recently used first. The list is short, so linear search is fine.
  private var entries: [(key: ArtworkKey, data: Data)] = []

  var count: Int { entries.count }

  mutating func data(for key: ArtworkKey) -> Data? {
    guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
    let entry = entries.remove(at: index)
    entries.append(entry)
    return entry.data
  }

  mutating func insert(_ data: Data, for key: ArtworkKey) {
    entries.removeAll { $0.key == key }
    guard data.count <= Self.maximumBytes else { return }
    entries.append((key, data))
    var bytes = entries.reduce(0) { $0 + $1.data.count }
    while entries.count > Self.maximumCount || bytes > Self.maximumBytes {
      bytes -= entries.removeFirst().data.count
    }
  }

  mutating func removeAll(from source: MediaSource.ID) {
    entries.removeAll { $0.key.source == source }
  }
}
