import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginAppleMusic
@testable import PluginMediaCore
@testable import PluginSpotify

/// Both media plugins in a real hub, on top of fake players and a fake clock.
@MainActor
final class MediaFixture {
  static let spotify = MediaSource.ID("spotify")
  static let music = MediaSource.ID("apple-music")

  let clock = TestClock()
  let store: InMemoryStore
  let hub: NotchRig
  let media: MediaCoordinator
  let spotifyBridge = FakePlayerBridge()
  let musicBridge = FakePlayerBridge()
  let downloads = DownloadLog()
  private(set) var bridgesCreated = 0

  init(musicIsRunning: Bool = false, store: InMemoryStore = InMemoryStore()) {
    self.store = store
    hub = NotchRig(store: store)
    media = MediaCoordinator(clock: clock.mediaClock) { [downloads] in
      try await downloads.fetch($0)
    }
    musicBridge.isRunning = musicIsRunning
  }

  func register() throws {
    try hub.plugins.register(SpotifyPlugin.self) { [self] in
      SpotifyPlugin(media: media, clock: clock.mediaClock) { [self] in
        bridgesCreated += 1
        return spotifyBridge
      }
    }
    try hub.plugins.register(AppleMusicPlugin.self) { [self] in
      AppleMusicPlugin(media: media, clock: clock.mediaClock) { [self] in
        bridgesCreated += 1
        return musicBridge
      }
    }
  }

  func session(_ source: MediaSource.ID) throws -> MediaSession {
    try #require(media.session(source))
  }

  var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }
  var publishers: [PluginID] { hub.activities.ranked.map(\.id.plugin) }
  var commandTitles: Set<String> { Set(hub.commands.search("").map(\.command.title)) }

  func performCommand(_ title: String) throws {
    let match = try #require(hub.commands.search(title).first)
    #expect(match.command.title == title)
    #expect(hub.commands.perform(match.id))
  }

  func playSpotify(_ title: String = "Song", position: Double = 0, state: String = "Playing") {
    spotifyBridge.stateOutput = FakePlayerBridge.state(
      state.lowercased(), id: "spotify:track:\(title)", title: title, artist: "Band",
      album: "Record", duration: 200_000, position: Int(position * 1000),
      artwork: "https://i.scdn.co/image/\(title)")
    spotifyBridge.notify([
      "Player State": state, "Track ID": "spotify:track:\(title)", "Name": title,
      "Artist": "Band", "Album": "Record", "Duration": "200000",
      "Playback Position": "\(position)",
    ])
  }

  func playMusic(_ title: String = "Tune", position: Double = 0, state: String = "Playing") {
    musicBridge.stateOutput = FakePlayerBridge.state(
      state.lowercased(), title: title, artist: "Singer", album: "LP", duration: 100_000,
      position: Int(position * 1000), artwork: PlayerReading.embeddedArtwork)
    musicBridge.notify([
      "Player State": state, "Name": title, "Artist": "Singer", "Album": "LP",
      "Total Time": "100000",
    ])
  }
}

actor DownloadLog {
  private(set) var urls: [URL] = []

  func fetch(_ url: URL) throws -> Data {
    urls.append(url)
    return Data(url.absoluteString.utf8)
  }
}
