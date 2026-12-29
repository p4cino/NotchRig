import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginAppleMusic
@testable import PluginMediaCore
@testable import PluginSpotify

/// Behaviour of one player: events, resynchronization, commands and permissions.
@MainActor
struct ScriptedPlayerTests {
  private let fixture: MediaFixture
  private var bridge: FakePlayerBridge { fixture.spotifyBridge }
  private let spotify = MediaFixture.spotify

  init() {
    fixture = MediaFixture()
  }

  private var state: MediaProviderState {
    get throws { try fixture.session(spotify).state }
  }

  private func elapsed() throws -> TimeInterval? {
    try state.snapshot?.elapsed(at: fixture.clock.now)
  }

  // MARK: Reading the state

  @Test func readsInitialStateWhenAccessWasGrantedBefore() async throws {
    bridge.stateOutput = FakePlayerBridge.state(
      "paused", id: "1", title: "Song", duration: 200_000, position: 30_000)
    try fixture.register()
    #expect(try state == .idle)
    await settle()

    #expect(try state.snapshot?.track.title == "Song")
    #expect(try elapsed() == 30)
    #expect(fixture.clock.sleeperCount == 1, "only the paused activity waits to expire")
  }

  @Test func playerThatIsNotRunningIsLeftAlone() async throws {
    bridge.isRunning = false
    try fixture.register()
    await settle()

    #expect(try state == .notRunning)
    #expect(bridge.scripts.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.activities.isEmpty)
  }

  @Test func interpolatesWithoutAskingThePlayer() async throws {
    try fixture.register()
    fixture.playSpotify(position: 10)
    await settle()
    let reads = bridge.stateReadCount

    await fixture.clock.advance(by: 20)
    #expect(try elapsed() == 30)
    #expect(bridge.stateReadCount == reads)
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test func noticesUnannouncedSeekAtNextResync() async throws {
    try fixture.register()
    fixture.playSpotify(position: 10)
    await settle()
    let reads = bridge.stateReadCount

    bridge.stateOutput = FakePlayerBridge.state(
      "playing", id: "spotify:track:Song", title: "Song", duration: 200_000, position: 150_000)
    await fixture.clock.advance(by: ScriptedPlayerProvider.resyncInterval)
    #expect(bridge.stateReadCount == reads + 1)
    #expect(try elapsed() == 150)
  }

  @Test func resyncThatConfirmsPositionDoesNotRepublish() async throws {
    try fixture.register()
    fixture.playSpotify(position: 10)
    await settle()
    let before = fixture.activities

    bridge.stateOutput = FakePlayerBridge.state(
      "playing", id: "spotify:track:Song", title: "Song", artist: "Band", album: "Record",
      duration: 200_000, position: 40_200)
    await fixture.clock.advance(by: ScriptedPlayerProvider.resyncInterval)
    #expect(fixture.activities == before)
  }

  @Test func resyncsSoonAfterTrackShouldHaveEnded() async throws {
    try fixture.register()
    fixture.playSpotify(position: 190)
    await settle()
    let reads = bridge.stateReadCount

    await fixture.clock.advance(by: 10.5)
    #expect(bridge.stateReadCount == reads)
    await fixture.clock.advance(by: 0.5)
    #expect(bridge.stateReadCount == reads + 1)
  }

  @Test func pausedPlayerIsNotPolled() async throws {
    try fixture.register()
    fixture.playSpotify(position: 10)
    await settle()
    fixture.playSpotify(position: 12, state: "Paused")
    await settle()
    let reads = bridge.stateReadCount

    await fixture.clock.advance(by: 3600)
    #expect(bridge.stateReadCount == reads)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(try elapsed() == 12)
  }

  @Test func newerNotificationWinsOverSlowReading() async throws {
    try fixture.register()
    await settle()
    bridge.isHolding = true
    fixture.playSpotify("Old")
    await settle()
    fixture.playSpotify("New")
    await settle()
    bridge.release()
    await settle()

    #expect(try state.snapshot?.track.title == "New")
    #expect(fixture.clock.sleeperCount == 1)
  }

  // MARK: Player lifecycle

  @Test func quittingEndsEverythingAndIgnoresLateNotification() async throws {
    try fixture.register()
    fixture.playSpotify()
    await settle()

    bridge.quit()
    fixture.playSpotify()
    await settle()

    #expect(try state == .notRunning)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func launchedPlayerIsReadOnceItHasSettled() async throws {
    bridge.isRunning = false
    try fixture.register()
    bridge.isRunning = true
    bridge.stateOutput = FakePlayerBridge.state("paused", id: "1", title: "Song")
    bridge.send(.launched)
    await settle()
    #expect(try state == .idle)
    #expect(bridge.scripts.isEmpty)

    await fixture.clock.advance(by: ScriptedPlayerProvider.settlingTime)
    #expect(try state.snapshot?.track.title == "Song")
  }

  // MARK: Commands

  @Test func commandsRunMatchingScripts() async throws {
    try fixture.register()
    fixture.playSpotify()
    await settle()
    let commands: [PlaybackCommand] = [.pause, .play, .next, .previous, .seek(to: 42)]
    for command in commands {
      fixture.media.send(command, to: spotify)
    }
    await settle()

    #expect(bridge.commandScripts == commands.map(SpotifyPlayer().script))
    #expect(bridge.promptCount == 0)
  }

  @Test func pauseAndSeekShowAtOnceAndSurviveStaleReading() async throws {
    try fixture.register()
    fixture.playSpotify(position: 10)
    await settle()
    let reads = bridge.stateReadCount

    fixture.media.send(.pause, to: spotify)
    fixture.media.send(.seek(to: 90), to: spotify)
    await settle()
    #expect(try !fixture.session(spotify).isPlaying)
    #expect(try elapsed() == 90)
    #expect(bridge.stateReadCount == reads, "the player still answers with its old state")

    bridge.stateOutput = FakePlayerBridge.state(
      "paused", id: "spotify:track:Song", title: "Song", duration: 200_000, position: 91_000)
    await fixture.clock.advance(by: ScriptedPlayerProvider.settlingTime)
    #expect(try elapsed() == 91)
  }

  @Test func failedCommandRestoresStateAndReportsError() async throws {
    try fixture.register()
    fixture.playSpotify()
    await settle()

    bridge.commandError = .commandFailed("timeout")
    fixture.media.send(.pause, to: spotify)
    await settle()
    #expect(try fixture.session(spotify).error == .commandFailed("timeout"))
    #expect(try fixture.session(spotify).isPlaying)

    bridge.commandError = nil
    fixture.media.send(.next, to: spotify)
    await settle()
    #expect(try fixture.session(spotify).error == nil)
  }

  @Test func openingReportsMissingPlayer() async throws {
    bridge.isRunning = false
    bridge.isInstalled = false
    try fixture.register()
    fixture.media.launch(spotify)
    await settle()
    #expect(try fixture.session(spotify).error == .playerNotInstalled)

    bridge.isInstalled = true
    fixture.media.launch(spotify)
    await settle()
    #expect(try fixture.session(spotify).error == nil)
    #expect(bridge.launchCount == 1)
  }

  // MARK: Permission

  @Test func neverPromptsWithoutUserAction() async throws {
    bridge.access = .undetermined
    try fixture.register()
    await settle()
    #expect(try state == .needsAccess(isDenied: false))

    fixture.playSpotify()
    fixture.media.refresh(spotify)
    fixture.media.loadArtwork(for: spotify)
    await settle()

    #expect(try state.snapshot?.track.title == "Song", "notifications need no permission")
    #expect(bridge.promptCount == 0)
    #expect(bridge.scripts.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func connectingPromptsOnceAndReadsState() async throws {
    bridge.access = .undetermined
    bridge.stateOutput = FakePlayerBridge.state("paused", id: "1", title: "Song")
    try fixture.register()
    await settle()

    fixture.media.connect(spotify)
    await settle()
    #expect(bridge.promptCount == 1)
    #expect(try state.snapshot?.track.title == "Song")

    fixture.media.send(.next, to: spotify)
    await settle()
    #expect(bridge.promptCount == 1)
  }

  @Test func refusalIsReportedAndRunsNoScript() async throws {
    bridge.access = .undetermined
    bridge.answer = .denied
    try fixture.register()
    fixture.playSpotify()
    fixture.media.send(.pause, to: spotify)
    await settle()

    #expect(try fixture.session(spotify).error == .accessDenied)
    #expect(try fixture.session(spotify).isPlaying)
    #expect(bridge.scripts.isEmpty)

    fixture.media.refresh(spotify)
    #expect(try fixture.session(spotify).error == nil)
  }

  @Test func denyingConnectTransitionsToDeniedState() async throws {
    bridge.access = .undetermined
    bridge.answer = .denied
    try fixture.register()
    await settle()
    #expect(try state == .needsAccess(isDenied: false))

    fixture.media.connect(spotify)
    await settle()
    #expect(try state == .needsAccess(isDenied: true))
    #expect(try fixture.session(spotify).error == .accessDenied)
  }

  @Test func launchNotificationDoesNotClobberLoadedTrack() async throws {
    try fixture.register()
    fixture.playSpotify("Already Playing")
    await settle()
    bridge.send(.launched)
    #expect(try state.snapshot?.track.title == "Already Playing")
  }

  @Test func quittingDuringResyncDoesNotRestoreIdleState() async throws {
    try fixture.register()
    await settle()
    bridge.isHolding = true
    fixture.media.refresh(spotify)
    await settle()

    bridge.quit()
    bridge.release()
    await settle()
    #expect(try state == .notRunning)
  }

  // MARK: Apple Music

  @Test func appleMusicKeepsNotifiedTrackWhenScriptCannotReadIt() async throws {
    fixture.musicBridge.isRunning = true
    try fixture.register()
    fixture.playMusic()
    fixture.musicBridge.stateOutput = FakePlayerBridge.state("playing", position: 20_000)
    await settle()

    let snapshot = try #require(try fixture.session(MediaFixture.music).snapshot)
    #expect(snapshot.track.title == "Tune")
    #expect(snapshot.track.duration == 100)
    #expect(snapshot.elapsed(at: fixture.clock.now) == 20)
  }

  @Test(arguments: ["Fast Forwarding", "Rewinding"])
  func appleMusicStaysPlayingDuringSeekStates(state: String) async throws {
    fixture.musicBridge.isRunning = true
    try fixture.register()
    fixture.playMusic(position: 10)
    await settle()

    fixture.musicBridge.stateOutput = FakePlayerBridge.state(
      "playing", title: "Tune", artist: "Singer", album: "LP", duration: 100_000,
      position: 45_000, artwork: PlayerReading.embeddedArtwork)
    fixture.musicBridge.notify([
      "Player State": state, "Name": "Tune", "Artist": "Singer", "Album": "LP",
      "Total Time": "100000",
    ])
    await settle()

    let session = try fixture.session(MediaFixture.music)
    #expect(session.isPlaying)
    #expect(session.snapshot?.track.title == "Tune")
    #expect(session.snapshot?.elapsed(at: fixture.clock.now) == 45)
    #expect(fixture.activities.count == 1)
  }
}
