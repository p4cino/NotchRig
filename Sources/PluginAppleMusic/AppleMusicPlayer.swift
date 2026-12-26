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

  let source = MediaSource(
    id: MediaSource.ID("apple-music"), name: "Apple Music", systemImage: "music.note")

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
