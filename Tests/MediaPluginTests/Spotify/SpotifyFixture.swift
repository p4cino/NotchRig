import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import PluginMediaCore
import Testing

@testable import PluginSpotify

/// The Spotify plugin in a real hub, with a fake player, a fake network, a fake Keychain, a fake
/// browser and a manual clock.
@MainActor
final class SpotifyFixture {
  static let source = MediaSource.ID("spotify")

  let clock = TestClock()
  let store: InMemoryStore
  let hub: NotchHub
  let media: MediaCoordinator
  let bridge = FakePlayerBridge()
  let http = SpotifyFakeHTTP()
  let keychain: SpotifyFakeKeychain
  let listener = SpotifyFakeListener()
  let opened = SpotifyOpenedURLs()
  let random: SpotifyFakeRandom
  var pluginID: PluginID { SpotifyPlugin.manifest.id }

  init(
    store: InMemoryStore = InMemoryStore(),
    keychain: SpotifyFakeKeychain = SpotifyFakeKeychain(),
    random: SpotifyFakeRandom = SpotifyFakeRandom()
  ) {
    self.store = store
    self.keychain = keychain
    self.random = random
    hub = NotchHub(store: store)
    media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
  }

  func register(clientID: String? = spotifyTestClientID) throws {
    if let clientID {
      store.setData(try JSONEncoder().encode(clientID), forKey: "plugin.\(pluginID).clientID")
    }
    try hub.plugins.register(SpotifyPlugin.self) { [self] in
      let services = SpotifyServices(
        http: http, keychain: keychain, listener: listener, random: random,
        sha256: { _ in Data(repeating: 7, count: 32) },
        openURL: { [opened] in opened.open($0) })
      return SpotifyPlugin(
        media: media, clock: clock.mediaClock, services: services
      ) { [bridge] in bridge }
    }
  }

  var plugin: SpotifyPlugin? { hub.plugins.activePlugin(pluginID) as? SpotifyPlugin }
  var queue: SpotifyQueueModel? { plugin?.queue }
  var session: MediaSession? { media.session(Self.source) }
  var upNext: [String] { session?.upNext.map(\.title) ?? [] }

  func restart() {
    hub.plugins.setEnabled(false, for: pluginID)
    hub.plugins.setEnabled(true, for: pluginID)
  }

  func play(_ title: String = "Song", state: String = "Playing") {
    bridge.stateOutput = FakePlayerBridge.state(
      state.lowercased(), id: "spotify:track:\(title)", title: title, artist: "Band",
      album: "Record", duration: 200_000, position: 0, artwork: "")
    bridge.notify([
      "Player State": state, "Track ID": "spotify:track:\(title)", "Name": title,
      "Artist": "Band", "Album": "Record", "Duration": "200000", "Playback Position": "0",
    ])
  }

  /// Presses *Sign in* and lets the browser answer with `query` (the state is added).
  func signIn(
    answering query: String = "code=the-code", tokens: String = spotifyTokenJSON()
  ) async throws {
    await http.enqueue("/api/token", json: tokens)
    try #require(queue).connect()
    await settle()
    let state = try #require(opened.state)
    try #require(listener.session).deliver("\(query)&state=\(state)")
    await settle()
  }

  func showQueue(_ isVisible: Bool = true) async {
    media.setQueueVisible(isVisible, for: Self.source)
    await settle()
  }
}
