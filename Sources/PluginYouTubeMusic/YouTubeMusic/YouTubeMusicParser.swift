import Foundation
import PluginMediaCore

/// A parsed snapshot report from a YouTube Music browser tab.
public struct YouTubeMusicReading: Hashable, Sendable {
  public enum Status: String, Hashable, Sendable {
    case noTab
    case idle
    case playing
    case paused
  }

  public var status: Status
  public var track: MediaTrack?
  public var elapsed: TimeInterval?
  public var artwork: MediaArtwork?
  public var playbackRate: Double

  public init(
    status: Status,
    track: MediaTrack? = nil,
    elapsed: TimeInterval? = nil,
    artwork: MediaArtwork? = nil,
    playbackRate: Double = 1
  ) {
    self.status = status
    self.track = track
    self.elapsed = elapsed
    self.artwork = artwork
    self.playbackRate = playbackRate
  }
}

/// Decodes and validates YouTube Music tab JSON output and merges readings into `PlaybackSnapshot`.
public enum YouTubeMusicParser {
  public static let maximumPayloadBytes = 256 * 1024
  public static let positionTolerance: TimeInterval = 0.5

  private struct RawPayload: Decodable {
    let status: String?
    let title: String?
    let artist: String?
    let album: String?
    let byline: String?
    let videoId: String?
    let duration: Double?
    let elapsed: Double?
    let artworkURL: String?
    let playbackRate: Double?
  }

  public static func parse(_ rawOutput: String) -> YouTubeMusicReading? {
    guard !rawOutput.isEmpty, rawOutput.utf8.count <= maximumPayloadBytes else { return nil }
    let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }

    guard let payload = try? JSONDecoder().decode(RawPayload.self, from: data),
      let statusRaw = payload.status,
      let status = YouTubeMusicReading.Status(rawValue: statusRaw)
    else {
      return nil
    }

    if status == .noTab || status == .idle {
      return YouTubeMusicReading(status: status)
    }

    let title = normalized(payload.title)
    var artist = normalized(payload.artist)
    var album = normalized(payload.album)
    let byline = normalized(payload.byline)
    if !byline.isEmpty {
      let components =
        byline
        .components(separatedBy: " • ")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      if artist.isEmpty, let first = components.first {
        artist = first
      }
      if album.isEmpty, components.count >= 2 {
        album = components[1]
      }
    }

    let rawVideoID = normalized(payload.videoId)
    let trackID = rawVideoID.isEmpty ? nil : "ytm:\(rawVideoID)"

    let duration = payload.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    let elapsed = payload.elapsed.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    let playbackRate = payload.playbackRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1

    let artwork = validatedArtwork(from: normalized(payload.artworkURL))
    let track: MediaTrack? =
      title.isEmpty
      ? nil
      : MediaTrack(
        id: trackID,
        title: title,
        artist: artist,
        album: album,
        duration: duration
      )

    return YouTubeMusicReading(
      status: status,
      track: track,
      elapsed: elapsed,
      artwork: artwork,
      playbackRate: playbackRate
    )
  }

  public static func snapshot(
    from reading: YouTubeMusicReading,
    previous: PlaybackSnapshot?,
    source: MediaSource.ID,
    at now: Date
  ) -> PlaybackSnapshot? {
    guard reading.status == .playing || reading.status == .paused,
      let reported = reading.track ?? previous?.track
    else {
      return nil
    }

    let isPlaying = reading.status == .playing
    guard let previous, previous.track.id == reported.id else {
      let elapsed = reading.elapsed ?? (previous == nil ? nil : 0)
      return PlaybackSnapshot(
        source: source,
        track: reported,
        artwork: reading.artwork,
        isPlaying: isPlaying,
        playbackRate: reading.playbackRate,
        elapsed: elapsed,
        at: now
      )
    }

    let track =
      reported.duration == nil
      ? MediaTrack(
        id: reported.id,
        title: reported.title,
        artist: reported.artist,
        album: reported.album,
        duration: previous.track.duration
      )
      : reported
    let artwork = reading.artwork ?? previous.artwork

    if reading.playbackRate != previous.playbackRate {
      var snapshot = PlaybackSnapshot(
        source: source,
        track: track,
        artwork: artwork,
        isPlaying: isPlaying,
        playbackRate: reading.playbackRate,
        elapsed: previous.elapsed(at: now),
        at: now
      )
      if let reportedElapsed = reading.elapsed.flatMap({
        min(max(0, $0), track.duration ?? .infinity)
      }),
        snapshot.elapsed(at: now).map({ abs($0 - reportedElapsed) > positionTolerance }) ?? true
      {
        snapshot.seek(to: reportedElapsed, at: now)
      }
      return snapshot
    }

    var snapshot = PlaybackSnapshot(
      source: source,
      track: track,
      artwork: artwork,
      isPlaying: previous.isPlaying,
      playbackRate: previous.playbackRate,
      elapsed: previous.elapsedAtReferenceDate,
      at: previous.referenceDate
    )
    snapshot.setPlaying(isPlaying, at: now)
    if let reportedElapsed = reading.elapsed.flatMap({
      min(max(0, $0), track.duration ?? .infinity)
    }),
      snapshot.elapsed(at: now).map({ abs($0 - reportedElapsed) > positionTolerance }) ?? true
    {
      snapshot.seek(to: reportedElapsed, at: now)
    }
    return snapshot
  }

  private static func normalized(_ value: String?) -> String {
    (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func validatedArtwork(from rawURL: String) -> MediaArtwork? {
    guard !rawURL.isEmpty,
      let url = URL(string: rawURL),
      url.scheme?.lowercased() == "https",
      let host = url.host,
      !host.isEmpty
    else {
      return nil
    }
    return .url(url)
  }
}
