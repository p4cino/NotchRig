import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import ProcessSpawn
import Testing

@testable import PluginAppleMusic
@testable import PluginMediaCore
@testable import PluginSpotify
@testable import PluginYouTubeMusic

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

@MainActor
private final class QueueTestHost: PluginHost {
  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
}

@MainActor
private final class QueueRecordingProvider: MediaQueueProvider {
  let source: MediaSource
  let canPlayQueuedTrack: Bool
  var errorToThrow: MediaError?
  private(set) var played: [(track: MediaTrack, index: Int)] = []
  var report: (@MainActor ([MediaTrack]) -> Void)?

  init(id: String, name: String, canPlay: Bool) {
    source = MediaSource(id: MediaSource.ID(id), name: name, systemImage: "music.note")
    canPlayQueuedTrack = canPlay
  }

  func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    onChange(.idle)
  }

  func stop() {
    report = nil
  }

  func send(_ command: PlaybackCommand) async throws {}

  func observeQueue(onChange: @escaping @MainActor ([MediaTrack]) -> Void) {
    report = onChange
  }

  func queueVisibilityDidChange(isVisible: Bool) {}

  func playQueuedTrack(_ track: MediaTrack, at index: Int) async throws {
    if let errorToThrow {
      throw errorToThrow
    }
    played.append((track, index))
  }
}

@MainActor
private final class QueueAwarePlayerBridge: PlayerBridge {
  var isRunning = true
  var access = AutomationAccess.granted
  var answer = AutomationAccess.granted
  var stateOutput = ""
  var queueOutput = ""
  var queueError: MediaError?
  var playQueueError: MediaError?

  private(set) var promptCount = 0
  private(set) var stateScripts: [PlayerScript] = []
  private(set) var queueScripts: [PlayerScript] = []
  private(set) var playQueueScripts: [PlayerScript] = []
  private var onEvent: (@MainActor (PlayerEvent) -> Void)?

  func notify(_ values: [String: String]) {
    onEvent?(.notification(PlayerNotification(values)))
  }

  func quit() {
    isRunning = false
    onEvent?(.terminated)
  }

  func launch() async throws {}

  func startObserving(_ onEvent: @escaping @MainActor (PlayerEvent) -> Void) {
    self.onEvent = onEvent
  }

  func stopObserving() {
    onEvent = nil
  }

  func automationAccess(askingUser: Bool) async -> AutomationAccess {
    if askingUser, access == .undetermined {
      promptCount += 1
      access = answer
    }
    return access
  }

  func run(_ script: PlayerScript) async throws -> String {
    if script.source.contains("playerStatus") {
      stateScripts.append(script)
      return stateOutput
    }
    if script.source.contains("shuffle enabled") {
      queueScripts.append(script)
      if let queueError { throw queueError }
      return queueOutput
    }
    if script.source.contains("database ID is targetID") {
      playQueueScripts.append(script)
      if let playQueueError { throw playQueueError }
      return ""
    }
    return ""
  }
}

@MainActor
private final class QueueFakeYouTubeMusicBridge: YouTubeMusicBridge {
  var running: [YouTubeMusicBrowser] = [.safari]
  var stateOutput = #"{"status":"noTab"}"#
  var queueActionOutput = #"{"status":"ok"}"#
  var commandError: MediaError?

  private(set) var executedScripts: [YouTubeMusicCommandScript] = []
  private(set) var queueActionScripts: [YouTubeMusicCommandScript] = []
  private var onEvent: (@MainActor (YouTubeMusicBrowserEvent) -> Void)?

  func emit(_ event: YouTubeMusicBrowserEvent) {
    onEvent?(event)
  }

  func runningBrowsers() -> [YouTubeMusicBrowser] { running }

  func startObserving(_ onEvent: @escaping @MainActor (YouTubeMusicBrowserEvent) -> Void) {
    self.onEvent = onEvent
  }

  func stopObserving() {
    onEvent = nil
  }

  func automationAccess(
    for browser: YouTubeMusicBrowser,
    askingUser: Bool
  ) async -> AutomationAccess { .granted }

  func run(_ script: YouTubeMusicCommandScript) async throws -> String {
    executedScripts.append(script)
    if script.arguments.first?.contains("ytmusic-player-queue-item") == true,
      script.arguments.count == 2
    {
      queueActionScripts.append(script)
      if let commandError { throw commandError }
      return queueActionOutput
    }
    return stateOutput
  }

  func openYouTubeMusic(in browser: YouTubeMusicBrowser?) async throws {}
}

@MainActor
private final class StubFallbackProvider: MediaProvider {
  let source = MediaSource(
    id: MediaSource.ID("fallback-stub"), name: "Stub", systemImage: "music.note")
  private var onChange: (@MainActor (MediaProviderState) -> Void)?

  func emit(_ state: MediaProviderState) {
    onChange?(state)
  }

  func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    self.onChange = onChange
    onChange(.idle)
  }

  func stop() {
    onChange = nil
  }

  func send(_ command: PlaybackCommand) async throws {}
}

@MainActor
struct PlayingNextQueueTests {
  private func makeContext(id: String = "dev.notchrig.queue-test") -> PluginContext {
    PluginContext(
      manifest: PluginManifest(
        id: PluginID(id),
        name: "Queue Test",
        summary: "Queue Test",
        category: .media,
        systemImage: "music.note",
        permissions: [.automation]
      ),
      host: QueueTestHost(),
      store: InMemoryStore()
    )
  }

  private func appleMusicRecord(
    id: String,
    title: String,
    artist: String = "",
    album: String = "",
    durationMs: String = ""
  ) -> String {
    [id, title, artist, album, durationMs].joined(separator: String(PlayerScript.fieldSeparator))
  }

  // MARK: Apple Music parsing & script safety

  @Test func appleMusicParsesDelimitedQueueWithSpecialCharactersAndCap() {
    let rs = String(AppleMusicPlayer.recordSeparator)
    let special = appleMusicRecord(
      id: "101",
      title: "Line1\nLine2,\t\"Quoted\"",
      artist: "A, B\tC",
      album: "missing value",
      durationMs: "215000"
    )
    let missingDuration = appleMusicRecord(
      id: "102",
      title: "No Duration",
      artist: "Artist",
      album: "Album",
      durationMs: "0"
    )
    let invalidID = appleMusicRecord(id: "not-a-number", title: "Skip Me")
    let negativeID = appleMusicRecord(id: "-5", title: "Skip Negative")
    let emptyTitle = appleMusicRecord(id: "103", title: "   ")
    let malformed = "only\u{1F}two"

    let output = [special, missingDuration, invalidID, negativeID, emptyTitle, malformed]
      .joined(separator: rs)
    let parsed = AppleMusicPlayer().parseQueue(output)
    #expect(parsed.count == 2)
    #expect(parsed[0].id == "apple-music-db:101")
    #expect(parsed[0].title == "Line1\nLine2,\t\"Quoted\"")
    #expect(parsed[0].artist == "A, B\tC")
    #expect(parsed[0].album == "")
    #expect(parsed[0].duration == 215)
    #expect(parsed[1].id == "apple-music-db:102")
    #expect(parsed[1].duration == nil)

    let overCap = (1...75).map {
      appleMusicRecord(id: "\($0)", title: "Track \($0)", durationMs: "60000")
    }.joined(separator: rs)
    let capped = AppleMusicPlayer().parseQueue(overCap)
    #expect(capped.count == MediaSession.maximumUpNextCount)
    #expect(capped.first?.id == "apple-music-db:1")
    #expect(capped.last?.id == "apple-music-db:50")
  }

  @Test func appleMusicQueueScriptRespectsShuffleAndEmptyContract() throws {
    let player = AppleMusicPlayer()
    let script = try #require(player.queueScript)
    #expect(script.source.contains("is not running then"))
    #expect(script.source.contains("if shuffle enabled then return \"\""))
    #expect(script.source.contains("on error\n  return \"\""))
    #expect(script.arguments == [String(MediaSession.maximumUpNextCount)])
    #expect(player.parseQueue("").isEmpty)
    #expect(player.parseQueue("   \n  ").isEmpty)
  }

  @Test func appleMusicValidatesDatabaseIDsAndPassesIDViaArgv() throws {
    let player = AppleMusicPlayer()
    #expect(AppleMusicPlayer.databaseID(from: "apple-music-db:1") == 1)
    #expect(AppleMusicPlayer.databaseID(from: "apple-music-db:536870911") == 536_870_911)

    let invalidIDs = [
      "",
      "apple-music-db:",
      "apple-music-db:0",
      "apple-music-db:-42",
      "apple-music-db:536870912",
      "apple-music-db:+42",
      "apple-music-db: 42",
      "apple-music-db:42abc",
      "spotify:track:42",
      "apple-music-db:42\" & (do shell script \"id\") & \"",
    ]
    for invalid in invalidIDs {
      #expect(AppleMusicPlayer.databaseID(from: invalid) == nil)
      #expect(player.playQueuedTrackScript(for: MediaTrack(id: invalid, title: "T")) == nil)
    }

    let first = try #require(
      player.playQueuedTrackScript(for: MediaTrack(id: "apple-music-db:42", title: "One")))
    let second = try #require(
      player.playQueuedTrackScript(
        for: MediaTrack(id: "apple-music-db:99999", title: "\" & (do shell script \"id\") & \"")))
    #expect(first.source == second.source)
    #expect(first.arguments == ["42"])
    #expect(second.arguments == ["99999"])
    #expect(!second.source.contains("99999"))
    #expect(!second.source.contains("do shell script"))
    #expect(first.source.contains("item 1 of argv"))
  }

  @Test func scriptedProviderReadsAppleMusicQueueOnlyWhenVisibleAndSkipsSafely() async throws {
    let clock = TestClock()
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = QueueAwarePlayerBridge()
    bridge.stateOutput = FakePlayerBridge.state(
      "playing", title: "Current", artist: "Artist", album: "LP", duration: 180_000, position: 5_000
    )
    bridge.queueOutput = [
      appleMusicRecord(id: "201", title: "Next One", artist: "A1", durationMs: "120000"),
      appleMusicRecord(id: "202", title: "Next Two", artist: "A2", durationMs: "95000"),
    ].joined(separator: String(AppleMusicPlayer.recordSeparator))

    let context = makeContext(id: "dev.notchrig.apple-music")
    let provider = ScriptedPlayerProvider(
      player: AppleMusicPlayer(),
      bridge: bridge,
      context: context,
      clock: clock.mediaClock
    )
    media.attach(provider, context: context)
    await settle()

    let source = AppleMusicPlayer().source.id
    #expect(media.session(source)?.canSkipToQueuedTrack == true)
    #expect(bridge.queueScripts.isEmpty, "queue must not be read while hidden")

    media.setQueueVisible(true, for: source)
    await settle()
    #expect(bridge.queueScripts.count == 1)
    #expect(media.session(source)?.upNext.map(\.title) == ["Next One", "Next Two"])

    let target = try #require(media.session(source)?.upNext[1])
    media.playQueuedTrack(target, at: 1, in: source)
    await settle()
    #expect(bridge.playQueueScripts.map(\.arguments) == [["202"]])

    bridge.queueOutput = ""
    bridge.stateOutput = FakePlayerBridge.state(
      "playing", title: "Next Two", artist: "A2", duration: 95_000, position: 1_000)
    await clock.advance(by: ScriptedPlayerProvider.settlingTime)
    await settle()
    #expect(media.session(source)?.snapshot?.track.title == "Next Two")
    #expect(media.session(source)?.upNext.isEmpty == true, "shuffle/empty clears queue")

    // Re-populate then quit clears queue.
    bridge.queueOutput = appleMusicRecord(id: "203", title: "Later")
    media.refresh(source)
    await settle()
    #expect(media.session(source)?.upNext.map(\.title) == ["Later"])
    bridge.quit()
    #expect(media.session(source)?.upNext.isEmpty == true)
  }

  @Test func scriptedProviderWithoutQueueHasZeroQueueOverhead() async throws {
    let clock = TestClock()
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = QueueAwarePlayerBridge()
    bridge.stateOutput = FakePlayerBridge.state(
      "playing", id: "spotify:track:1", title: "Song", duration: 180_000, position: 1_000)
    let provider = ScriptedPlayerProvider(
      player: SpotifyPlayer(),
      bridge: bridge,
      context: makeContext(id: "dev.notchrig.spotify-test"),
      clock: clock.mediaClock
    )
    media.attach(provider, context: makeContext(id: "dev.notchrig.spotify-test"))
    media.setQueueVisible(true, for: SpotifyPlayer().source.id)
    await settle()

    #expect(media.session(SpotifyPlayer().source.id)?.canSkipToQueuedTrack == false)
    #expect(bridge.queueScripts.isEmpty)
    #expect(media.session(SpotifyPlayer().source.id)?.upNext.isEmpty == true)
  }

  @Test func scriptedProviderDoesNotPromptForQueueAndClearsOnQueueError() async throws {
    let clock = TestClock()
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = QueueAwarePlayerBridge()
    bridge.access = .undetermined
    bridge.stateOutput = FakePlayerBridge.state("playing", title: "Now")
    bridge.queueOutput = appleMusicRecord(id: "301", title: "Queued")
    let provider = ScriptedPlayerProvider(
      player: AppleMusicPlayer(),
      bridge: bridge,
      context: makeContext(id: "dev.notchrig.apple-music-perm"),
      clock: clock.mediaClock
    )
    let source = AppleMusicPlayer().source.id
    media.attach(provider, context: makeContext(id: "dev.notchrig.apple-music-perm"))
    bridge.notify(["Player State": "Playing", "Name": "Now"])
    media.setQueueVisible(true, for: source)
    await settle()
    #expect(bridge.promptCount == 0)
    #expect(bridge.queueScripts.isEmpty)

    bridge.access = .granted
    media.refresh(source)
    await settle()
    #expect(media.session(source)?.upNext.map(\.title) == ["Queued"])

    bridge.queueError = .commandFailed("unavailable")
    media.refresh(source)
    await settle()
    #expect(media.session(source)?.upNext.isEmpty == true)
  }

  // MARK: YouTube Music single-call queue & argv safety

  @Test func youtubeMusicParsesQueueFromSingleStatePayloadWithSafetyAndCap() throws {
    let json = """
      {
        "status": "playing",
        "title": "Current",
        "artist": "Main",
        "videoId": "curr",
        "duration": 200,
        "elapsed": 12,
        "queue": [
          {"index": 4, "title": "Song A", "byline": "Artist A • 3:42", "duration": "3:42"},
          {"index": 5, "title": "Long Track", "byline": "", "duration": "1:02:03"},
          {"index": 6, "title": "Missing Dur", "duration": "--:--"},
          {"index": 7, "title": "Live Item", "duration": "LIVE"},
          {"index": 8, "title": "Bad Dur", "duration": "1:99"},
          {"index": -1, "title": "Negative Index", "duration": "2:00"},
          {"index": 9, "title": "   ", "duration": "2:00"}
        ]
      }
      """
    let reading = try #require(YouTubeMusicParser.parse(json))
    #expect(reading.queue.count == 5)
    #expect(reading.queue[0].domIndex == 4)
    #expect(reading.queue[0].track.title == "Song A")
    #expect(reading.queue[0].track.artist == "Artist A")
    #expect(reading.queue[0].track.album == "")
    #expect(reading.queue[0].track.duration == 222)
    #expect(reading.queue[1].track.duration == 3723)
    #expect(reading.queue[2].track.artist == "")
    #expect(reading.queue[2].track.duration == nil)
    #expect(reading.queue[3].track.duration == nil)
    #expect(reading.queue[4].track.duration == nil)

    let manyItems = (1...75).map { idx in
      #"{"index":\#(idx),"title":"T\#(idx)","duration":"1:00"}"#
    }.joined(separator: ",")
    let cappedReading = try #require(
      YouTubeMusicParser.parse(#"{"status":"playing","title":"Now","queue":[\#(manyItems)]}"#))
    #expect(cappedReading.queue.count == MediaSession.maximumUpNextCount)
    #expect(cappedReading.queue.first?.domIndex == 1)
    #expect(cappedReading.queue.last?.domIndex == 50)

    let idleReading = try #require(
      YouTubeMusicParser.parse(#"{"status":"idle","queue":[{"index":1,"title":"Ignored"}]}"#))
    #expect(idleReading.queue.isEmpty)
  }

  @Test func youtubeMusicStateScriptReadsQueueInSingleCallAndPlayScriptUsesArgv() throws {
    for browser in YouTubeMusicBrowser.allCases {
      let state = YouTubeMusicScript.stateScript(in: browser)
      #expect(state.arguments.count == 1)
      #expect(
        state.arguments[0].contains("ytmusic-player-queue #contents ytmusic-player-queue-item"))
      #expect(state.arguments[0].contains("queue.length < 50"))

      #expect(YouTubeMusicScript.playQueueItemScript(at: -1, in: browser) == nil)
      #expect(
        YouTubeMusicScript.playQueueItemScript(
          at: YouTubeMusicScript.maximumQueueIndex + 1, in: browser) == nil)

      let zero = try #require(YouTubeMusicScript.playQueueItemScript(at: 0, in: browser))
      let twelve = try #require(YouTubeMusicScript.playQueueItemScript(at: 12, in: browser))
      #expect(zero.source == twelve.source)
      #expect(zero.arguments.count == 2)
      #expect(zero.arguments[1] == "0")
      #expect(twelve.arguments[1] == "12")
      #expect(!twelve.source.contains("12"))
      #expect(twelve.source.contains("as integer"))
      #expect(twelve.source.contains(#"tabURL is "https://music.youtube.com""#))
    }
  }

  @Test func youtubeMusicProviderUsesSingleCallQueueAndHandlesDomIndicesAndErrors() async throws {
    let clock = TestClock()
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = QueueFakeYouTubeMusicBridge()
    bridge.stateOutput = """
      {
        "status": "playing",
        "title": "Current",
        "videoId": "v0",
        "duration": 200,
        "elapsed": 10,
        "queue": [
          {"index": 4, "title": "First Up", "byline": "Artist 1", "duration": "2:30"},
          {"index": 6, "title": "Second Up", "byline": "Artist 2", "duration": "3:00"}
        ]
      }
      """
    let context = makeContext(id: "dev.notchrig.ytm-queue")
    let provider = YouTubeMusicProvider(
      bridge: bridge,
      context: context,
      clock: clock.mediaClock
    )
    let source = YouTubeMusicProvider.defaultSource.id
    media.attach(provider, context: context)
    await settle()

    #expect(bridge.executedScripts.count == 1, "queue rides inside the single state read")
    #expect(media.session(source)?.canSkipToQueuedTrack == true)
    #expect(media.session(source)?.upNext.map(\.title) == ["First Up", "Second Up"])

    let second = try #require(media.session(source)?.upNext[1])
    media.playQueuedTrack(second, at: 1, in: source)
    await settle()
    #expect(bridge.queueActionScripts.map { $0.arguments[1] } == ["6"])
    #expect(media.session(source)?.error == nil)

    // Non-ok response surfaces an error and refreshes state.
    bridge.queueActionOutput = #"{"status":"outOfBounds"}"#
    media.playQueuedTrack(second, at: 1, in: source)
    await settle()
    #expect(media.session(source)?.error != nil)

    // Switching to idle clears the queue.
    bridge.stateOutput = #"{"status":"idle"}"#
    media.refresh(source)
    await settle()
    #expect(media.session(source)?.upNext.isEmpty == true)
  }

  @Test func fallbackProviderClearsStaleBrowserQueueWhenFallbackTakesOver() async throws {
    let clock = TestClock()
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let primary = QueueRecordingProvider(id: "youtube-music", name: "YouTube Music", canPlay: true)
    let fallback = StubFallbackProvider()
    let composite = YouTubeMusicFallbackProvider(
      primary: primary,
      fallback: fallback,
      isFallbackEnabled: true
    )
    let source = primary.source.id
    media.attach(composite, context: makeContext(id: "dev.notchrig.ytm-fallback"))

    let track = MediaTrack(id: "q1", title: "Browser Next", artist: "Artist", duration: 180)
    primary.report?([track])
    #expect(media.session(source)?.upNext == [track])
    #expect(media.session(source)?.canSkipToQueuedTrack == true)

    // Fallback starts playing while primary is idle -> fallback takes over and queue clears.
    let fallbackSnapshot = PlaybackSnapshot(
      source: fallback.source.id,
      track: MediaTrack(id: "f1", title: "Other App"),
      isPlaying: true,
      elapsed: 5,
      at: clock.now
    )
    fallback.emit(.loaded(fallbackSnapshot))
    #expect(media.session(source)?.snapshot?.track.title == "Other App")
    #expect(media.session(source)?.upNext.isEmpty == true)

    // Direct call into composite while fallback owns playback is refused.
    do {
      try await composite.playQueuedTrack(track, at: 0)
      Issue.record("Expected fallback queue selection to throw")
    } catch {
      #expect(error is MediaError)
    }
    #expect(primary.played.isEmpty)

    // Fallback stops playing -> ownership returns to primary.
    fallback.emit(.idle)
    #expect(media.session(source)?.upNext == [track])
    media.playQueuedTrack(track, at: 0, in: source)
    await settle()
    #expect(primary.played.count == 1)
    #expect(primary.played[0].track == track)
  }

  // MARK: MediaCoordinator routing & safety

  @Test func coordinatorRoutesWritableQueueAndGuardsReadOnlyBoundsAndMismatches() async throws {
    let media = MediaCoordinator { _ in Data() }
    let writable = QueueRecordingProvider(id: "writable", name: "Writable", canPlay: true)
    let readOnly = QueueRecordingProvider(id: "readonly", name: "ReadOnly", canPlay: false)
    media.attach(writable, context: makeContext(id: "dev.notchrig.writable"))
    media.attach(readOnly, context: makeContext(id: "dev.notchrig.readonly"))

    let trackA = MediaTrack(id: "a", title: "A", artist: "Artist", duration: 100)
    let trackB = MediaTrack(id: "b", title: "B", artist: "Artist", duration: 120)
    writable.report?([trackA, trackB])
    readOnly.report?([trackA])

    #expect(media.session(writable.source.id)?.canSkipToQueuedTrack == true)
    #expect(media.session(readOnly.source.id)?.canSkipToQueuedTrack == false)

    // Read-only queue ignores clicks.
    media.playQueuedTrack(trackA, at: 0, in: readOnly.source.id)
    await settle()
    #expect(readOnly.played.isEmpty)

    // Out-of-bounds, negative, mismatched ID, and unknown source are ignored.
    media.playQueuedTrack(trackA, at: -1, in: writable.source.id)
    media.playQueuedTrack(trackA, at: 2, in: writable.source.id)
    media.playQueuedTrack(trackB, at: 0, in: writable.source.id)
    media.playQueuedTrack(trackA, at: 0, in: MediaSource.ID("missing"))
    await settle()
    #expect(writable.played.isEmpty)

    // Valid skip routes through and surfaces provider errors.
    media.playQueuedTrack(trackB, at: 1, in: writable.source.id)
    await settle()
    #expect(writable.played.count == 1)
    #expect(writable.played[0].track == trackB)
    #expect(writable.played[0].index == 1)

    writable.errorToThrow = .commandFailed("skip failed")
    media.playQueuedTrack(trackA, at: 0, in: writable.source.id)
    await settle()
    #expect(media.session(writable.source.id)?.error == .commandFailed("skip failed"))
  }

  @Test func spotifyRemainsReadOnlyWithoutModifyPermission() async throws {
    #expect(SpotifyPlugin.manifest.permissions == [.automation, .keychain])
    let fixture = SpotifyFixture()
    try fixture.register()
    await settle()
    #expect(fixture.session?.canSkipToQueuedTrack == false)
    let provider = SpotifyQueueProvider(
      player: ScriptedPlayerProvider(
        player: SpotifyPlayer(),
        bridge: QueueAwarePlayerBridge(),
        context: makeContext(id: "dev.notchrig.spotify-ro")
      ),
      model: try #require(fixture.queue)
    )
    #expect(!provider.canPlayQueuedTrack)
  }

  #if os(macOS)
    @Test func appleMusicAndYouTubeQueueScriptsCompileWithOsacompile() async throws {
      let folder = try TemporaryFolder()
      let appleScripts = [
        try #require(AppleMusicPlayer().queueScript),
        try #require(
          AppleMusicPlayer().playQueuedTrackScript(
            for: MediaTrack(id: "apple-music-db:1", title: "T"))),
      ]
      for (index, script) in appleScripts.enumerated() {
        let sourceFile = try folder.file("music-queue-\(index).applescript", script.source)
        let compiledPath = folder.path("music-queue-\(index).scpt")
        let result = try await BoundedSubprocess.run(
          executable: URL(fileURLWithPath: "/usr/bin/osacompile"),
          arguments: ["-o", compiledPath, sourceFile.path(percentEncoded: false)]
        )
        #expect(result.status == 0, "music queue script \(index): \(result.errorOutput)")
      }

      let installed = [YouTubeMusicBrowser.safari, .chrome].filter {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleIdentifier) != nil
      }
      for browser in installed {
        let script = try #require(YouTubeMusicScript.playQueueItemScript(at: 0, in: browser))
        let sourceFile = try folder.file("ytm-queue-\(browser.rawValue).applescript", script.source)
        let compiledPath = folder.path("ytm-queue-\(browser.rawValue).scpt")
        let result = try await BoundedSubprocess.run(
          executable: URL(fileURLWithPath: "/usr/bin/osacompile"),
          arguments: ["-o", compiledPath, sourceFile.path(percentEncoded: false)]
        )
        #expect(result.status == 0, "\(browser.rawValue) queue script: \(result.errorOutput)")
      }
    }

    @Test func interactiveQueueViewFitsInsideExpandedNotchBounds() {
      let bounds = CGSize(width: 608, height: 192)
      let media = MediaCoordinator { _ in Data() }
      let provider = QueueRecordingProvider(id: "apple-music", name: "Apple Music", canPlay: true)
      media.attach(provider, context: makeContext(id: "dev.notchrig.layout-queue"))
      provider.report?(
        (1...6).map {
          MediaTrack(
            id: "apple-music-db:\($0)",
            title: "Queued Song Title Number \($0)",
            artist: "Artist Name \($0)",
            duration: TimeInterval(180 + $0 * 15)
          )
        })

      let view = NowPlayingView(media: media, home: provider.source.id)
      let size = NSHostingController(rootView: view).sizeThatFits(in: bounds)
      #expect(size.width <= bounds.width + 0.5, "width \(size.width)")
      #expect(size.height <= bounds.height + 0.5, "height \(size.height)")
      #expect(size.height > 0)

      provider.report?([])
      let emptySize = NSHostingController(rootView: view).sizeThatFits(in: bounds)
      #expect(emptySize.height < size.height, "empty queue should collapse Up Next section")
    }
  #endif
}
