import Foundation
import PluginMediaCore

/// The Music app's AppleScript dictionary and notification format.
///
/// macOS 26.0 cannot read `current track` when it is not in the user's library (FB19908171), so
/// every field may be missing from a script result. Notifications always carry the metadata.
/// Tracks are identified by their metadata, because the two channels encode the persistent
/// identifier differently and omit it for some streams.
struct AppleMusicPlayer: ScriptedPlayer {
  static let bundleIdentifier = "com.apple.Music"
  static let notificationName = "com.apple.Music.playerInfo"
  static let recordSeparator: Character = "\u{1E}"
  static let queueTrackIDPrefix = "apple-music-db:"
  /// Upper bound for exact 30-bit signed AppleScript integers.
  static let maximumAppleScriptInteger = 536_870_911

  let source = MediaSource(
    id: MediaSource.ID("apple-music"), name: "Apple Music", systemImage: "music.note")

  var canPlayQueuedTrack: Bool { true }

  let stateScript = PlayerScript(
    telling: bundleIdentifier,
    to: """
      set fieldSeparator to character id 31
      set {trackTitle, trackArtist, trackAlbum} to {"", "", ""}
      set {trackDuration, trackPosition, trackArtwork} to {"", "", ""}
      set playerStatus to "stopped"
      set playbackState to player state
      if playbackState is in {playing, fast forwarding, rewinding} then
        set playerStatus to "playing"
      else if playbackState is paused then
        set playerStatus to "paused"
      end if
      try
        set trackPosition to (player position * 1000) div 1
      end try
      try
        set trackTitle to name of current track
      end try
      try
        set trackArtist to artist of current track
      end try
      try
        set trackAlbum to album of current track
      end try
      try
        set trackDuration to ((duration of current track) * 1000) div 1
      end try
      try
        if (count of artworks of current track) > 0 then
          set trackArtwork to item 1 of argv
        end if
      end try
      return playerStatus & fieldSeparator & fieldSeparator & trackTitle & fieldSeparator & ¬
        trackArtist & fieldSeparator & trackAlbum & fieldSeparator & trackDuration & ¬
        fieldSeparator & trackPosition & fieldSeparator & trackArtwork
      """,
    arguments: [PlayerReading.embeddedArtwork]
  )

  /// Reads upcoming tracks from `current playlist` when shuffle is off.
  ///
  /// Music.app does not expose shuffled Up Next order, so shuffle enabled returns `""` honestly
  /// rather than presenting the wrong sequential playlist order.
  var queueScript: PlayerScript? {
    PlayerScript(
      telling: Self.bundleIdentifier,
      to: """
        set recordSeparator to character id 30
        set fieldSeparator to character id 31
        set maxItems to (item 1 of argv) as integer
        try
          if shuffle enabled then return ""
        on error
          return ""
        end try
        try
          set currentPlaylist to current playlist
          set currentIndex to index of current track
          set totalTracks to count of tracks of currentPlaylist
        on error
          return ""
        end try
        if currentIndex < 1 or currentIndex >= totalTracks or maxItems <= 0 then return ""
        set startIndex to currentIndex + 1
        set endIndex to currentIndex + maxItems
        if endIndex > totalTracks then set endIndex to totalTracks
        set rows to {}
        repeat with i from startIndex to endIndex
          try
            set t to track i of currentPlaylist
            set dbID to (database ID of t) as text
            set trackTitle to ""
            set trackArtist to ""
            set trackAlbum to ""
            set trackDuration to ""
            try
              set trackTitle to name of t
            end try
            try
              set trackArtist to artist of t
            end try
            try
              set trackAlbum to album of t
            end try
            try
              set trackDuration to ((duration of t) * 1000) div 1
            end try
            if trackTitle is not "" then
              set end of rows to dbID & fieldSeparator & trackTitle & fieldSeparator & ¬
                trackArtist & fieldSeparator & trackAlbum & fieldSeparator & trackDuration
            end if
          end try
        end repeat
        set previousDelimiters to AppleScript's text item delimiters
        set AppleScript's text item delimiters to recordSeparator
        set output to rows as text
        set AppleScript's text item delimiters to previousDelimiters
        return output
        """,
      arguments: [String(MediaSession.maximumUpNextCount)]
    )
  }

  func parseQueue(_ output: String) -> [MediaTrack] {
    guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    var tracks: [MediaTrack] = []
    tracks.reserveCapacity(min(MediaSession.maximumUpNextCount, 16))
    for record in output.split(separator: Self.recordSeparator, omittingEmptySubsequences: true) {
      if tracks.count >= MediaSession.maximumUpNextCount { break }
      let fields = record.split(
        separator: PlayerScript.fieldSeparator,
        omittingEmptySubsequences: false
      ).map { $0 == "missing value" ? "" : String($0) }
      guard fields.count == 5,
        let databaseID = Self.parseDatabaseID(
          fields[0].trimmingCharacters(in: .whitespacesAndNewlines))
      else { continue }
      let title = fields[1]
      guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
      let duration = Double(fields[4].trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
        $0.isFinite && $0 > 0 ? $0 / 1000 : nil
      }
      tracks.append(
        MediaTrack(
          id: "\(Self.queueTrackIDPrefix)\(databaseID)",
          title: title,
          artist: fields[2],
          album: fields[3],
          duration: duration
        )
      )
    }
    return tracks
  }

  func playQueuedTrackScript(for track: MediaTrack) -> PlayerScript? {
    guard let databaseID = Self.databaseID(from: track.id) else { return nil }
    return PlayerScript(
      telling: Self.bundleIdentifier,
      to: """
        set targetID to (item 1 of argv) as integer
        set matches to (tracks of current playlist whose database ID is targetID)
        if (count of matches) is 0 then
          error "Queued track is no longer in the current playlist." number -1728
        end if
        play item 1 of matches
        """,
      arguments: [String(databaseID)]
    )
  }

  static func databaseID(from trackID: String) -> Int? {
    guard trackID.hasPrefix(queueTrackIDPrefix) else { return nil }
    return parseDatabaseID(String(trackID.dropFirst(queueTrackIDPrefix.count)))
  }

  private static func parseDatabaseID(_ raw: String) -> Int? {
    guard !raw.isEmpty,
      raw.allSatisfy({ $0.isASCII && $0.isNumber }),
      let value = Int(raw),
      value > 0,
      value <= maximumAppleScriptInteger
    else { return nil }
    return value
  }

  func script(for command: PlaybackCommand) -> PlayerScript {
    switch command {
    case .play: PlayerScript(telling: Self.bundleIdentifier, to: "play")
    case .pause: PlayerScript(telling: Self.bundleIdentifier, to: "pause")
    case .next: PlayerScript(telling: Self.bundleIdentifier, to: "next track")
    // Like the button in Music: restarts the track unless it has only just begun.
    case .previous: PlayerScript(telling: Self.bundleIdentifier, to: "back track")
    case .seek(let elapsed): .seek(to: elapsed, in: Self.bundleIdentifier)
    }
  }

  /// Checks the title first, because the player may have moved on since the script was requested.
  func artworkScript(for track: MediaTrack) -> PlayerScript? {
    PlayerScript(
      telling: Self.bundleIdentifier,
      to: """
        if name of current track is not (item 1 of argv) then return ""
        return raw data of artwork 1 of current track
        """,
      arguments: [track.title]
    )
  }

  func reading(from notification: PlayerNotification) -> PlayerReading? {
    guard let state = Self.playerState(from: notification) else { return nil }
    let track = notification.text("Name").map {
      MediaTrack(
        title: $0,
        artist: notification.text("Artist") ?? "",
        album: notification.text("Album") ?? "",
        duration: notification.seconds(milliseconds: "Total Time")
      )
    }
    return PlayerReading(state: state, track: track)
  }

  private static func playerState(from notification: PlayerNotification) -> PlayerReading.State? {
    if let state = notification.state { return state }
    switch notification.text("Player State")?.lowercased() {
    case "fast forwarding", "rewinding": return .playing
    default: return nil
    }
  }
}
