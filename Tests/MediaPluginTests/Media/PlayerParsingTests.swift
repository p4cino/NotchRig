import Foundation
import Testing

@testable import PluginAppleMusic
@testable import PluginMediaCore
@testable import PluginSpotify

struct PlayerParsingTests {
  // MARK: Spotify

  @Test func readsSpotifyNotification() throws {
    let reading = try #require(
      SpotifyPlayer().reading(
        from: PlayerNotification([
          "Player State": "Playing", "Track ID": "spotify:track:1", "Name": "Song",
          "Artist": "Band", "Album": "Record", "Duration": "213560",
          "Playback Position": "85.22799682617188",
        ])))
    #expect(reading.state == .playing)
    #expect(
      reading.track
        == MediaTrack(
          id: "spotify:track:1", title: "Song", artist: "Band", album: "Record", duration: 213.56))
    #expect(reading.elapsed == 85.22799682617188)
  }

  /// Spotify sends nothing but the state when it quits.
  @Test func readsBareStoppedNotification() {
    let reading = SpotifyPlayer().reading(from: PlayerNotification(["Player State": "Stopped"]))
    #expect(reading == PlayerReading(state: .stopped))
  }

  @Test func ignoresNotificationWithoutKnownState() {
    #expect(SpotifyPlayer().reading(from: PlayerNotification([:])) == nil)
    #expect(AppleMusicPlayer().reading(from: PlayerNotification(["Player State": "?"])) == nil)
  }

  // MARK: Apple Music

  @Test func appleMusicNotificationAndScriptAgreeOnTrackIdentity() throws {
    let notified = try #require(
      AppleMusicPlayer().reading(
        from: PlayerNotification([
          "Player State": "Paused", "Name": "Song", "Artist": "Band", "Album": "Record",
          "Total Time": "200000", "PersistentID": "-42",
        ])))
    let scripted = try #require(
      PlayerReading(
        scriptOutput: FakePlayerBridge.state(
          "paused", title: "Song", artist: "Band", album: "Record", duration: 200_000,
          position: 1500, artwork: PlayerReading.embeddedArtwork)))
    #expect(notified.track == scripted.track)
    #expect(notified.elapsed == nil)
    #expect(scripted.elapsed == 1.5)
    #expect(scripted.artwork == .onDemand)
  }

  @Test(arguments: ["Fast Forwarding", "Rewinding", "fast forwarding", "rewinding"])
  func appleMusicTreatsSeekStatesAsPlayingInNotifications(state: String) throws {
    let notification = PlayerNotification([
      "Player State": state, "Name": "Song", "Artist": "Band", "Album": "Record",
      "Total Time": "200000",
    ])
    let reading = try #require(AppleMusicPlayer().reading(from: notification))
    #expect(reading.state == .playing)
    #expect(reading.track?.title == "Song")
    #expect(SpotifyPlayer().reading(from: notification) == nil)
  }

  @Test func appleMusicStateScriptReadsStateOnceAndTreatsSeekStatesAsPlaying() {
    let source = AppleMusicPlayer().stateScript.source
    #expect(source.contains("{playing, fast forwarding, rewinding}"))
    #expect(source.components(separatedBy: "player state").count == 2)
  }

  // MARK: Script results

  /// macOS 26.0 reports state and position but no track for songs outside the library.
  @Test func readsStateWithoutTrack() {
    let reading = PlayerReading(scriptOutput: FakePlayerBridge.state("playing", position: 3000))
    #expect(reading == PlayerReading(state: .playing, elapsed: 3))
  }

  @Test func treatsMissingValueAsEmpty() {
    let output = FakePlayerBridge.state("playing", title: "Song", artist: "missing value")
    #expect(PlayerReading(scriptOutput: output)?.track?.artist == "")
  }

  @Test(arguments: ["", "playing", "dancing\u{1F}\u{1F}\u{1F}\u{1F}\u{1F}\u{1F}\u{1F}"])
  func rejectsMalformedResult(output: String) {
    #expect(PlayerReading(scriptOutput: output) == nil)
  }

  @Test func acceptsOnlySecureArtworkURLs() throws {
    let secure = "https://i.scdn.co/image/1"
    let uppercase = "HTTPS://i.scdn.co/image/2"
    let url = try #require(URL(string: secure))
    let uppercaseURL = try #require(URL(string: uppercase))
    func artwork(_ text: String) -> MediaArtwork? {
      PlayerReading(scriptOutput: FakePlayerBridge.state("playing", title: "a", artwork: text))?
        .artwork
    }
    #expect(artwork(secure) == .url(url))
    #expect(artwork(uppercase) == .url(uppercaseURL))
    #expect(artwork("http://example.com/1") == nil)
    #expect(artwork("file:///etc/passwd") == nil)
  }

  // MARK: Scripts

  @Test func metadataIsAnArgumentAndNeverPartOfTheSource() throws {
    let hostile = "\" & (do shell script \"touch /tmp/pwned\") & \""
    let player = AppleMusicPlayer()
    let script = try #require(player.artworkScript(for: MediaTrack(title: hostile)))
    #expect(script.arguments == [hostile])
    #expect(script.source == player.artworkScript(for: MediaTrack(title: "Song"))?.source)
  }

  @Test(
    arguments: [
      (12.3456, "12345"), (-5, "0"), (.nan, "0"), (.infinity, "0"), (1e12, "500000000"),
    ] as [(Double, String)])
  func seekPassesWholeMilliseconds(elapsed: Double, expected: String) {
    for player in [SpotifyPlayer(), AppleMusicPlayer()] as [any ScriptedPlayer] {
      #expect(player.script(for: .seek(to: elapsed)).arguments == [expected])
    }
  }

  @Test func everyScriptChecksThatThePlayerIsRunning() {
    for player in [SpotifyPlayer(), AppleMusicPlayer()] as [any ScriptedPlayer] {
      let commands: [PlaybackCommand] = [.play, .pause, .next, .previous, .seek(to: 1)]
      let scripts = commands.map(player.script) + [player.stateScript]
      #expect(Set(scripts.map(\.source)).count == scripts.count)
      #expect(scripts.allSatisfy { $0.source.contains("is not running then") })
    }
  }

  @Test(
    arguments: [
      ("execution error: Not authorized to send Apple events to Music. (-1743)\n", .accessDenied),
      ("execution error: The player is not running. (-600)", .playerNotRunning),
      ("execution error: Oops (-1728)", .commandFailed("execution error: Oops (-1728)")),
    ] as [(String, MediaError)])
  func mapsScriptErrors(message: String, expected: MediaError) {
    #expect(ScriptRunner.error(from: message) == expected)
  }

  @Test func decodesAppleScriptData() {
    #expect(AppleScriptData.decode("«data tdtaFFd80a»") == Data([0xFF, 0xD8, 0x0A]))
    for malformed in ["", "FFD8", "«data tdta»", "«data tdtaFFF»", "«data tdtaXY»", "«data"] {
      #expect(AppleScriptData.decode(malformed) == nil)
    }
  }

  // MARK: Artwork cache

  @Test func cacheDropsLeastRecentlyUsedCovers() throws {
    func key(_ id: Int) throws -> ArtworkKey {
      try #require(
        ArtworkKey(
          PlaybackSnapshot(
            source: MediaSource.ID(id.isMultiple(of: 2) ? "even" : "odd"),
            track: MediaTrack(id: "\(id)", title: ""), artwork: .onDemand, isPlaying: true,
            elapsed: 0, at: .distantPast)))
    }
    var cache = ArtworkCache()
    for id in 0..<ArtworkCache.maximumCount {
      cache.insert(Data([UInt8(id)]), for: try key(id))
    }
    #expect(cache.data(for: try key(0)) == Data([0]))
    cache.insert(Data([99]), for: try key(99))
    #expect(cache.count == ArtworkCache.maximumCount)
    #expect(cache.data(for: try key(0)) != nil)
    #expect(cache.data(for: try key(1)) == nil)

    cache.insert(Data(count: ArtworkCache.maximumBytes), for: try key(100))
    #expect(cache.count == 1)
    cache.insert(Data(count: ArtworkCache.maximumBytes + 1), for: try key(101))
    #expect(cache.count == 1)
    cache.removeAll(from: MediaSource.ID("even"))
    #expect(cache.count == 0)
  }
}
