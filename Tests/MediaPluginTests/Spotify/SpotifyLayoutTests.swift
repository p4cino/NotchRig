#if os(macOS)
  import AppKit
  import NotchTestSupport
  import PluginMediaCore
  import SwiftUI
  import Testing

  @testable import PluginSpotify

  /// The expanded notch is 608 × 192 pt. The player with its "Playing Next" list has to fit.
  @MainActor
  struct SpotifyLayoutTests {
    private let bounds = CGSize(width: 608, height: 192)

    private func fits(_ fixture: SpotifyFixture) throws {
      let queue = try #require(fixture.queue)
      let view = NowPlayingView(media: fixture.media, home: SpotifyFixture.source) {
        SpotifyQueueStatusView(queue: queue)
      }
      let size = NSHostingController(rootView: view).sizeThatFits(in: bounds)
      #expect(size.height <= bounds.height + 0.5, "height \(size.height)")
      #expect(size.width <= bounds.width + 0.5, "width \(size.width)")
      #expect(size.height > 0)
    }

    @Test func playerWithAFullQueueFits() async throws {
      let fixture = SpotifyFixture()
      try fixture.register()
      await settle()
      try await fixture.signIn()
      await fixture.http.enqueue(
        "/v1/me/player/queue",
        json: spotifyQueueJSON(["One", "Two", "Three", "Four", "Five", "Six"]))
      fixture.play("A rather long title of a song that does not fit one line")
      await fixture.showQueue()
      try #require(fixture.upNext.count == 6)
      try fits(fixture)
    }

    @Test func playerWithASignInPromptAndAnErrorFits() async throws {
      let fixture = SpotifyFixture()
      try fixture.register()
      await settle()
      fixture.play("Song")
      try fits(fixture)
      try #require(fixture.queue).connect()
      await settle()
      try fits(fixture)
    }
  }
#endif
