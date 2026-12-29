import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginAppleMusic
@testable import PluginMediaCore
@testable import PluginSpotify

/// Behaviour of both plugins together: source switching, contributions, artwork and cleanup.
@MainActor
struct MediaCoordinatorTests {
  private let fixture: MediaFixture
  private var media: MediaCoordinator { fixture.media }
  private let spotify = MediaFixture.spotify
  private let music = MediaFixture.music
  private let spotifyPlugin = SpotifyPlugin.manifest.id
  private let musicPlugin = AppleMusicPlugin.manifest.id

  init() {
    fixture = MediaFixture(musicIsRunning: true)
  }

  private func start() async throws {
    try fixture.register()
    await settle()
  }

  // MARK: Manifests

  @Test func pluginsAreIndependentAndEnabledByDefault() async throws {
    try await start()
    #expect(SpotifyPlugin.manifest.isEnabledByDefault)
    #expect(AppleMusicPlugin.manifest.isEnabledByDefault)
    #expect(SpotifyPlugin.manifest.permissions == [.automation, .keychain])
    #expect(AppleMusicPlugin.manifest.permissions == [.automation])
    #expect(media.sessions.map(\.id) == [music, spotify])

    fixture.hub.plugins.setEnabled(false, for: spotifyPlugin)
    #expect(media.sessions.map(\.id) == [music])
    fixture.hub.plugins.setEnabled(true, for: spotifyPlugin)
    #expect(media.sessions.map(\.id) == [music, spotify])
  }

  // MARK: Source switching

  @Test func sourceThatStartsPlayingBecomesActive() async throws {
    try await start()
    fixture.playSpotify()
    #expect(media.activeSource == spotify)
    fixture.playMusic()
    #expect(media.activeSource == music)
    #expect(fixture.publishers == [musicPlugin])
    #expect(fixture.hub.expandedPlugin == musicPlugin)
  }

  @Test func userSelectionHoldsUntilAnotherSourceStarts() async throws {
    try await start()
    fixture.playSpotify()
    fixture.playMusic()
    media.select(spotify)
    #expect(fixture.publishers == [spotifyPlugin])

    fixture.playMusic("Next Tune")
    await settle()
    #expect(media.activeSource == spotify, "a track change is not a start")

    fixture.playMusic("Next Tune", state: "Paused")
    fixture.playMusic("Next Tune")
    #expect(media.activeSource == music)
  }

  @Test func selectingUnknownSourceDoesNothing() async throws {
    try await start()
    let active = media.activeSource
    media.select(MediaSource.ID("missing"))
    #expect(media.activeSource == active)
  }

  @Test func quittingActivePlayerFallsBackToTheOther() async throws {
    try await start()
    fixture.playMusic()
    fixture.playSpotify()
    fixture.spotifyBridge.quit()
    #expect(media.activeSource == music)
    #expect(fixture.publishers == [musicPlugin])
  }

  @Test func pausedSourceBecomesActiveWhenCurrentSourceIsEmpty() async throws {
    fixture.spotifyBridge.isRunning = false
    try await start()
    #expect(media.activeSource == spotify)

    fixture.playMusic(state: "Paused")
    await settle()
    #expect(media.activeSource == music)
    #expect(fixture.publishers == [musicPlugin])
  }

  @Test func detachCancelsAllChainedActions() async throws {
    try await start()
    fixture.playSpotify()
    await settle()
    fixture.spotifyBridge.isHolding = true
    media.send(.next, to: spotify)
    media.send(.previous, to: spotify)
    media.send(.play, to: spotify)
    await settle()
    let scripts = fixture.spotifyBridge.scripts.count

    media.detach(spotify)
    fixture.spotifyBridge.release()
    await settle()
    #expect(fixture.spotifyBridge.scripts.count == scripts)
  }

  // MARK: Live Activity

  @Test func activityCountsDownToEndOfTrack() async throws {
    try await start()
    fixture.playSpotify(position: 50)
    let now = fixture.clock.now
    let activity = try #require(fixture.activities.first)
    #expect(activity.content == .countdown((now - 50)...(now + 150)))
    #expect(activity.title == "Song, Band")
    #expect(activity.relevantContexts == [.media])
    #expect(activity.priority == .standard)
  }

  @Test func streamCountsUpAndUnknownPositionShowsTitle() async throws {
    fixture.spotifyBridge.access = .undetermined
    fixture.musicBridge.access = .undetermined
    try await start()
    fixture.spotifyBridge.notify([
      "Player State": "Playing", "Name": "Radio", "Playback Position": "5",
    ])
    #expect(fixture.activities.map(\.content) == [.elapsed(since: fixture.clock.now - 5)])

    fixture.playMusic()
    #expect(fixture.activities.map(\.content) == [.text("Tune")])
  }

  @Test func pausedActivityIsAmbientAndExpires() async throws {
    try await start()
    fixture.playSpotify()
    fixture.playSpotify(state: "Paused")
    await settle()
    #expect(fixture.activities.map(\.content) == [.text("Paused")])
    #expect(fixture.activities.map(\.priority) == [.ambient])

    await fixture.clock.advance(by: MediaCoordinator.pausedActivityLifetime)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)

    fixture.playSpotify()
    #expect(fixture.activities.count == 1)
  }

  @Test func resumingCancelsExpiry() async throws {
    try await start()
    fixture.playSpotify(state: "Paused")
    await settle()
    fixture.playSpotify()
    await fixture.clock.advance(by: MediaCoordinator.pausedActivityLifetime)
    #expect(fixture.activities.count == 1)
  }

  // MARK: Command Palette

  @Test func commandsFollowState() async throws {
    fixture.musicBridge.isRunning = false
    fixture.spotifyBridge.access = .undetermined
    try await start()
    #expect(
      fixture.commandTitles == [
        "Open Apple Music", "Show Apple Music in Notch", "Connect Spotify",
      ])

    fixture.playSpotify()
    #expect(
      fixture.commandTitles == [
        "Open Apple Music", "Show Apple Music in Notch", "Pause Spotify", "Next Track in Spotify",
        "Previous Track in Spotify",
      ])
  }

  @Test func commandsControlTheirOwnPlayer() async throws {
    try await start()
    fixture.playSpotify()
    fixture.playMusic()
    await settle()

    try fixture.performCommand("Pause Spotify")
    try fixture.performCommand("Next Track in Apple Music")
    await settle()
    let tune = try #require(fixture.session(music).snapshot?.track)
    let artworkScript = try #require(AppleMusicPlayer().artworkScript(for: tune))
    #expect(fixture.spotifyBridge.commandScripts == [SpotifyPlayer().script(for: .pause)])
    #expect(
      fixture.musicBridge.commandScripts == [
        artworkScript, AppleMusicPlayer().script(for: .next),
      ])
    #expect(fixture.commandTitles.contains("Play Spotify"))

    try fixture.performCommand("Show Spotify in Notch")
    #expect(media.activeSource == spotify)
  }

  // MARK: Artwork

  @Test func downloadsCoverOnlyOnRequestAndCachesIt() async throws {
    try await start()
    fixture.musicBridge.artworkOutput = "«data tdtaFFD8»"

    // Paused source does not auto-download, and manual artwork stays out of its Live Activity.
    fixture.playSpotify("P", state: "Paused")
    await settle()
    #expect(await fixture.downloads.urls.isEmpty)
    #expect(fixture.activities.first?.thumbnailData == nil)

    media.loadArtwork(for: spotify)
    await settle()
    #expect(try fixture.session(spotify).artwork == Data("https://i.scdn.co/image/P".utf8))
    #expect(fixture.activities.first?.thumbnailData == nil)
    #expect(await fixture.downloads.urls.count == 1)

    // Active playing source auto-downloads once and populates thumbnailData.
    fixture.playSpotify("A")
    await settle()
    let coverA = Data("https://i.scdn.co/image/A".utf8)
    #expect(try fixture.session(spotify).artwork == coverA)
    #expect(fixture.activities.first?.thumbnailData == coverA)
    #expect(await fixture.downloads.urls.count == 2)

    media.loadArtwork(for: spotify)
    await settle()
    #expect(await fixture.downloads.urls.count == 2)

    // Track switch clears stale cover & thumbnail immediately, then fetches the new track.
    fixture.playSpotify("B")
    #expect(try fixture.session(spotify).artwork == nil)
    #expect(fixture.activities.first?.thumbnailData == nil)
    await settle()
    let coverB = Data("https://i.scdn.co/image/B".utf8)
    #expect(try fixture.session(spotify).artwork == coverB)
    #expect(fixture.activities.first?.thumbnailData == coverB)
    #expect(await fixture.downloads.urls.count == 3)

    // Returning to A hits the cache without downloading again.
    fixture.playSpotify("A")
    await settle()
    #expect(try fixture.session(spotify).artwork == coverA)
    #expect(fixture.activities.first?.thumbnailData == coverA)
    #expect(await fixture.downloads.urls.count == 3)

    // Inactive playing source does not auto-fetch until selected.
    fixture.playMusic("M")
    await settle()
    #expect(fixture.musicBridge.commandScripts.map(\.arguments) == [["M"]])
    media.select(spotify)
    fixture.playMusic("N")
    await settle()
    #expect(fixture.musicBridge.commandScripts.map(\.arguments) == [["M"]])
    media.select(music)
    await settle()
    #expect(fixture.musicBridge.commandScripts.map(\.arguments) == [["M"], ["N"]])
    #expect(fixture.activities.first?.thumbnailData == Data([0xFF, 0xD8]))
  }

  @Test func appleMusicExportsItsOwnCover() async throws {
    try await start()
    fixture.musicBridge.artworkOutput = "«data tdtaFFD8»"
    fixture.playMusic("Tune")
    await settle()
    #expect(try fixture.session(music).artwork == Data([0xFF, 0xD8]))
    #expect(fixture.activities.first?.thumbnailData == Data([0xFF, 0xD8]))
    #expect(fixture.musicBridge.commandScripts.map(\.arguments) == [["Tune"]])

    media.loadArtwork(for: music)
    await settle()
    #expect(fixture.musicBridge.commandScripts.map(\.arguments) == [["Tune"]])
    #expect(await fixture.downloads.urls.isEmpty)
  }

  @Test func coverOfPreviousTrackIsDiscarded() async throws {
    try await start()
    // Let Old finish its initial state read without artwork, then hold an explicit Old export.
    fixture.musicBridge.artworkOutput = ""
    fixture.playMusic("Old")
    await settle()
    fixture.musicBridge.artworkOutput = "«data tdtaFFD8»"
    fixture.musicBridge.isHolding = true
    media.loadArtwork(for: music)
    await settle()
    fixture.musicBridge.artworkOutput = ""
    fixture.playMusic("New")
    fixture.musicBridge.release()
    await settle()
    #expect(try fixture.session(music).snapshot?.track.title == "New")
    #expect(try fixture.session(music).artwork == nil)
    #expect(fixture.activities.first?.thumbnailData == nil)
    #expect(fixture.musicBridge.commandScripts.map(\.arguments) == [["Old"], ["Old"], ["New"]])
  }

  @Test func failedDownloadDoesNotRetryLoopUntilRefreshAndPauseClearsThumbnail() async throws {
    let clock = TestClock()
    let hub = NotchHub(store: InMemoryStore())
    let downloads = ToggleableDownloadLog()
    let bridge = FakePlayerBridge()
    let media = MediaCoordinator(clock: clock.mediaClock) { [downloads] in
      try await downloads.fetch($0)
    }
    try hub.plugins.register(SpotifyPlugin.self) {
      SpotifyPlugin(media: media, clock: clock.mediaClock) { bridge }
    }
    await settle()

    func play(_ title: String, position: Double = 0, state: String = "Playing") {
      bridge.stateOutput = FakePlayerBridge.state(
        state.lowercased(), id: "spotify:track:\(title)", title: title, artist: "Band",
        album: "Record", duration: 200_000, position: Int(position * 1000),
        artwork: "https://i.scdn.co/image/\(title)")
      bridge.notify([
        "Player State": state, "Track ID": "spotify:track:\(title)", "Name": title,
        "Artist": "Band", "Album": "Record", "Duration": "200000",
        "Playback Position": "\(position)",
      ])
    }

    play("A")
    await settle()
    #expect(await downloads.urls.count == 1)
    #expect(try #require(media.session(spotify)).artwork == nil)
    #expect(hub.activities.ranked.first?.activity.thumbnailData == nil)

    // Resync, position update, and pause/resume must not retry-loop for the same failed track.
    play("A", position: 10)
    await settle()
    await clock.advance(by: ScriptedPlayerProvider.resyncInterval)
    play("A", position: 12, state: "Paused")
    await settle()
    play("A", position: 12, state: "Playing")
    await settle()
    #expect(await downloads.urls.count == 1)

    // Explicit refresh clears the failure marker and allows a retry.
    await downloads.setShouldFail(false)
    media.refresh(spotify)
    await settle()
    let coverA = Data("https://i.scdn.co/image/A".utf8)
    #expect(await downloads.urls.count == 2)
    #expect(try #require(media.session(spotify)).artwork == coverA)
    #expect(hub.activities.ranked.first?.activity.thumbnailData == coverA)

    // Pausing clears thumbnailData while keeping cached artwork; resuming restores without refetch.
    play("A", position: 15, state: "Paused")
    await settle()
    #expect(try #require(media.session(spotify)).artwork == coverA)
    #expect(hub.activities.ranked.first?.activity.thumbnailData == nil)

    play("A", position: 15, state: "Playing")
    #expect(hub.activities.ranked.first?.activity.thumbnailData == coverA)
    await settle()
    #expect(await downloads.urls.count == 2)
  }

  // MARK: Disabling

  @Test func disabledPluginsAreNeverInstantiated() async throws {
    try fixture.register()
    fixture.hub.plugins.setEnabled(false, for: spotifyPlugin)
    fixture.hub.plugins.setEnabled(false, for: musicPlugin)

    let relaunched = MediaFixture(store: fixture.store)
    try relaunched.register()
    await settle()
    #expect(relaunched.bridgesCreated == 0)
    #expect(relaunched.media.sessions.isEmpty)
    #expect(relaunched.media.activeSource == nil)
  }

  @Test func disablingStopsEverythingImmediately() async throws {
    weak var plugin: (any NotchPlugin)?
    try await start()
    plugin = fixture.hub.plugins.activePlugin(spotifyPlugin)
    fixture.playSpotify()
    await settle()
    #expect(plugin != nil)
    #expect(fixture.clock.sleeperCount == 1)

    fixture.hub.plugins.setEnabled(false, for: spotifyPlugin)
    #expect(!fixture.spotifyBridge.isObserved)
    #expect(media.session(spotify) == nil)
    #expect(media.activeSource == music)
    #expect(fixture.activities.isEmpty)
    #expect(!fixture.commandTitles.contains { $0.contains("Spotify") })

    await settle()
    #expect(plugin == nil, "the instance must be released")
    #expect(fixture.clock.sleeperCount == 0)
    let scripts = fixture.spotifyBridge.scripts.count
    fixture.playSpotify("Late")
    await fixture.clock.advance(by: 24 * 3600)
    #expect(fixture.spotifyBridge.scripts.count == scripts)
    #expect(fixture.spotifyBridge.promptCount == 0)
    #expect(fixture.activities.isEmpty)
  }

  @Test func disablingOnePluginLeavesTheOtherRunning() async throws {
    try await start()
    fixture.playSpotify()
    fixture.playMusic()
    await settle()
    fixture.hub.plugins.setEnabled(false, for: musicPlugin)
    #expect(media.activeSource == spotify)
    #expect(fixture.publishers == [spotifyPlugin])
    #expect(fixture.spotifyBridge.isObserved)

    let reads = fixture.spotifyBridge.stateReadCount
    let musicReads = fixture.musicBridge.stateReadCount
    await fixture.clock.advance(by: ScriptedPlayerProvider.resyncInterval)
    #expect(fixture.spotifyBridge.stateReadCount == reads + 1)
    #expect(fixture.musicBridge.stateReadCount == musicReads)
  }

  /// The fake finishes its work despite cancellation, as an uncooperative system call would.
  @Test func workThatFinishesAfterDisablingHasNoEffect() async throws {
    try await start()
    fixture.playSpotify()
    await settle()
    fixture.spotifyBridge.isHolding = true
    media.refresh(spotify)
    media.send(.next, to: spotify)
    media.send(.previous, to: spotify)
    await settle()
    let scripts = fixture.spotifyBridge.scripts.count

    fixture.hub.plugins.setEnabled(false, for: spotifyPlugin)
    fixture.spotifyBridge.release()
    await settle()

    #expect(fixture.spotifyBridge.scripts.count == scripts, "queued commands must not run")
    #expect(media.session(spotify) == nil)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func permissionGrantedAfterDisablingIsDiscarded() async throws {
    fixture.spotifyBridge.access = .undetermined
    try await start()
    fixture.spotifyBridge.isHolding = true
    media.send(.play, to: spotify)
    await settle()
    #expect(fixture.spotifyBridge.promptCount == 1)

    fixture.hub.plugins.setEnabled(false, for: spotifyPlugin)
    fixture.spotifyBridge.release()
    await settle()
    #expect(fixture.spotifyBridge.scripts.isEmpty)
  }

  @Test func reenabledPluginStartsFresh() async throws {
    try await start()
    fixture.playSpotify("Old")
    await settle()
    media.loadArtwork(for: spotify)
    await settle()
    fixture.hub.plugins.setEnabled(false, for: spotifyPlugin)
    fixture.spotifyBridge.stateOutput = FakePlayerBridge.state("stopped")
    fixture.hub.plugins.setEnabled(true, for: spotifyPlugin)
    await settle()

    #expect(try fixture.session(spotify).state == .idle)
    #expect(try fixture.session(spotify).artwork == nil)
    #expect(fixture.spotifyBridge.isObserved)
  }
}

private actor ToggleableDownloadLog {
  private(set) var urls: [URL] = []
  private var shouldFail = true

  func setShouldFail(_ shouldFail: Bool) {
    self.shouldFail = shouldFail
  }

  func fetch(_ url: URL) throws -> Data {
    urls.append(url)
    if shouldFail {
      throw URLError(.cannotLoadFromNetwork)
    }
    return Data(url.absoluteString.utf8)
  }
}
