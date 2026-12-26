import Foundation

/// A partial report from a player. A `nil` field means "not reported", not "none".
public struct PlayerReading: Hashable, Sendable {
  public enum State: String, Hashable, Sendable {
    case playing
    case paused
    case stopped
  }

  public var state: State
  public var track: MediaTrack?
  public var elapsed: TimeInterval?
  public var artwork: MediaArtwork?

  public init(
    state: State,
    track: MediaTrack? = nil,
    elapsed: TimeInterval? = nil,
    artwork: MediaArtwork? = nil
  ) {
    self.state = state
    self.track = track
    self.elapsed = elapsed
    self.artwork = artwork
  }
}

extension PlayerReading {
  /// Artwork field of a script result meaning that the player can export the image.
  public static let embeddedArtwork = "embedded"

  /// Parses the result of a state script: state, track identifier, title, artist, album,
  /// duration and position in milliseconds, and artwork, separated by
  /// `PlayerScript.fieldSeparator`.
  public init?(scriptOutput: String) {
    let fields = scriptOutput.split(
      separator: PlayerScript.fieldSeparator, omittingEmptySubsequences: false
    ).map { $0 == "missing value" ? "" : String($0) }
    guard fields.count == 8, let state = State(rawValue: fields[0]) else { return nil }

    self.init(state: state, elapsed: Self.seconds(milliseconds: fields[6]))
    if !fields[2].isEmpty {
      track = MediaTrack(
        id: fields[1].isEmpty ? nil : fields[1],
        title: fields[2],
        artist: fields[3],
        album: fields[4],
        duration: Self.seconds(milliseconds: fields[5])
      )
    }
    if fields[7] == Self.embeddedArtwork {
      artwork = .onDemand
    } else if let url = URL(string: fields[7]), url.scheme?.lowercased() == "https" {
      artwork = .url(url)
    }
  }

  fileprivate static func seconds(milliseconds: String) -> TimeInterval? {
    Double(milliseconds).map { $0 / 1000 }
  }
}

/// Payload of a player's distributed notification, with every value converted to text.
public struct PlayerNotification: Hashable, Sendable {
  private let values: [String: String]

  public init(_ values: [String: String]) {
    self.values = values
  }

  /// Both Spotify and Music use this key. `nil` for a state this app does not know.
  public var state: PlayerReading.State? {
    values["Player State"].flatMap { PlayerReading.State(rawValue: $0.lowercased()) }
  }

  /// Returns `nil` for a missing or empty value.
  public func text(_ key: String) -> String? {
    values[key].flatMap { $0.isEmpty ? nil : $0 }
  }

  public func seconds(_ key: String) -> TimeInterval? {
    values[key].flatMap(Double.init)
  }

  public func seconds(milliseconds key: String) -> TimeInterval? {
    values[key].flatMap(PlayerReading.seconds(milliseconds:))
  }
}

extension PlaybackSnapshot {
  /// Smaller differences between the expected and the reported position are measurement noise.
  /// Ignoring them keeps the snapshot, and with it the Live Activity, unchanged.
  static let positionTolerance: TimeInterval = 0.5

  /// Completes `reading` with what `previous` already told us. Returns `nil` when nothing is
  /// loaded.
  init?(
    _ reading: PlayerReading,
    previous: PlaybackSnapshot?,
    source: MediaSource.ID,
    at now: Date
  ) {
    guard reading.state != .stopped, let reported = reading.track ?? previous?.track else {
      return nil
    }
    let isPlaying = reading.state == .playing
    guard let previous, previous.track.id == reported.id else {
      // A track that follows another one starts at the beginning. Without a previous track the
      // plugin has joined in the middle, so the position is unknown.
      let elapsed = reading.elapsed ?? (previous == nil ? nil : 0)
      self.init(
        source: source, track: reported, artwork: reading.artwork, isPlaying: isPlaying,
        elapsed: elapsed, at: now)
      return
    }

    let track =
      reported.duration == nil
      ? MediaTrack(
        id: reported.id, title: reported.title, artist: reported.artist, album: reported.album,
        duration: previous.track.duration)
      : reported
    self.init(
      source: source, track: track, artwork: reading.artwork ?? previous.artwork,
      isPlaying: previous.isPlaying, playbackRate: previous.playbackRate,
      elapsed: previous.elapsedAtReferenceDate, at: previous.referenceDate)
    setPlaying(isPlaying, at: now)
    if let reportedElapsed = clampedToTrack(reading.elapsed),
      elapsed(at: now).map({ abs($0 - reportedElapsed) > Self.positionTolerance }) ?? true
    {
      seek(to: reportedElapsed, at: now)
    }
  }
}
