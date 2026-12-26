import Foundation
import PluginMediaCore

/// Spotify's AppleScript dictionary and notification format.
struct SpotifyPlayer: ScriptedPlayer {
  static let bundleIdentifier = "com.spotify.client"
  static let notificationName = "com.spotify.client.PlaybackStateChanged"

  let source = MediaSource(
    id: MediaSource.ID("spotify"), name: "Spotify", systemImage: "waveform")

  /// `duration` is in milliseconds, although the dictionary documents seconds.
  let stateScript = PlayerScript(
    telling: bundleIdentifier,
    to: """
      set fieldSeparator to character id 31
      set {trackID, trackTitle, trackArtist, trackAlbum} to {"", "", "", ""}
      set {trackDuration, trackPosition, trackArtwork} to {"", "", ""}
      set playerStatus to "stopped"
      if player state is playing then set playerStatus to "playing"
      if player state is paused then set playerStatus to "paused"
      try
        set trackPosition to (player position * 1000) div 1
      end try
      try
        set trackID to id of current track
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
        set trackDuration to duration of current track
      end try
      try
        set trackArtwork to artwork url of current track
      end try
      return playerStatus & fieldSeparator & trackID & fieldSeparator & trackTitle & ¬
        fieldSeparator & trackArtist & fieldSeparator & trackAlbum & fieldSeparator & ¬
        trackDuration & fieldSeparator & trackPosition & fieldSeparator & trackArtwork
      """
  )

  func script(for command: PlaybackCommand) -> PlayerScript {
    switch command {
    case .play: PlayerScript(telling: Self.bundleIdentifier, to: "play")
    case .pause: PlayerScript(telling: Self.bundleIdentifier, to: "pause")
    case .next: PlayerScript(telling: Self.bundleIdentifier, to: "next track")
    case .previous: PlayerScript(telling: Self.bundleIdentifier, to: "previous track")
    case .seek(let elapsed): .seek(to: elapsed, in: Self.bundleIdentifier)
    }
  }

  func reading(from notification: PlayerNotification) -> PlayerReading? {
    guard let state = notification.state else { return nil }
    let track = notification.text("Name").map {
      MediaTrack(
        id: notification.text("Track ID"),
        title: $0,
        artist: notification.text("Artist") ?? "",
        album: notification.text("Album") ?? "",
        duration: notification.seconds(milliseconds: "Duration")
      )
    }
    return PlayerReading(
      state: state, track: track, elapsed: notification.seconds("Playback Position"))
  }
}
