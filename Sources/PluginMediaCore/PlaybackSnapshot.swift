import Foundation

public struct MediaTrack: Identifiable, Hashable, Sendable {
  public let id: String
  public let title: String
  public let artist: String
  public let album: String
  /// `nil` when unknown or endless, as for a radio station.
  public let duration: TimeInterval?

  /// Omit `id` for players without a stable one: the track is then identified by its metadata.
  public init(
    id: String? = nil,
    title: String,
    artist: String = "",
    album: String = "",
    duration: TimeInterval? = nil
  ) {
    self.id = id ?? [title, artist, album].joined(separator: "\u{1F}")
    self.title = title
    self.artist = artist
    self.album = album
    self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
  }
}

/// Where the cover of a track comes from.
public enum MediaArtwork: Hashable, Sendable {
  case url(URL)
  case data(Data)
  /// The provider returns it from `loadArtwork(for:)`, because reading it eagerly is expensive.
  case onDemand
}

/// What a player was doing at `referenceDate`.
///
/// Position is stored as a point in time rather than a running value. Everything later is
/// computed from it, so progress moves smoothly without asking the player again.
public struct PlaybackSnapshot: Hashable, Sendable {
  public let source: MediaSource.ID
  public let track: MediaTrack
  public let artwork: MediaArtwork?
  public private(set) var isPlaying: Bool
  /// Speed while playing, where 1 is normal.
  public let playbackRate: Double
  /// `nil` when the player did not report a position.
  public private(set) var elapsedAtReferenceDate: TimeInterval?
  public private(set) var referenceDate: Date

  public init(
    source: MediaSource.ID,
    track: MediaTrack,
    artwork: MediaArtwork? = nil,
    isPlaying: Bool,
    playbackRate: Double = 1,
    elapsed: TimeInterval?,
    at referenceDate: Date
  ) {
    self.source = source
    self.track = track
    self.artwork = artwork
    self.isPlaying = isPlaying
    self.playbackRate = playbackRate.isFinite && playbackRate > 0 ? playbackRate : 1
    self.referenceDate = referenceDate
    elapsedAtReferenceDate = clampedToTrack(elapsed)
  }

  public func elapsed(at date: Date) -> TimeInterval? {
    guard let elapsedAtReferenceDate else { return nil }
    guard isPlaying else { return elapsedAtReferenceDate }
    let progress = date.timeIntervalSince(referenceDate) * playbackRate
    return clampedToTrack(elapsedAtReferenceDate + progress)
  }

  public func remaining(at date: Date) -> TimeInterval? {
    guard let duration = track.duration, let elapsed = elapsed(at: date) else { return nil }
    return duration - elapsed
  }

  /// The date playback would have started at had it never been paused, or `nil` unless playing
  /// from a known position.
  public var startDate: Date? {
    guard isPlaying, let elapsedAtReferenceDate else { return nil }
    let offset = -elapsedAtReferenceDate / playbackRate
    guard offset.isFinite else { return nil }
    let date = referenceDate.addingTimeInterval(offset)
    return date.timeIntervalSinceReferenceDate.isFinite ? date : nil
  }

  /// The span the system can animate progress over, or `nil` unless playing a track of known
  /// length from a known position.
  public var playbackInterval: ClosedRange<Date>? {
    guard let startDate, let duration = track.duration else { return nil }
    let span = duration / playbackRate
    guard span.isFinite else { return nil }
    let endDate = startDate.addingTimeInterval(span)
    guard endDate.timeIntervalSinceReferenceDate.isFinite, endDate >= startDate else {
      return nil
    }
    return startDate...endDate
  }

  public mutating func seek(to elapsed: TimeInterval, at date: Date) {
    elapsedAtReferenceDate = clampedToTrack(elapsed)
    referenceDate = date
  }

  public mutating func setPlaying(_ isPlaying: Bool, at date: Date) {
    guard isPlaying != self.isPlaying else { return }
    elapsedAtReferenceDate = elapsed(at: date)
    referenceDate = date
    self.isPlaying = isPlaying
  }

  func clampedToTrack(_ elapsed: TimeInterval?) -> TimeInterval? {
    guard let elapsed, elapsed.isFinite else { return nil }
    return min(max(0, elapsed), track.duration ?? .infinity)
  }
}
