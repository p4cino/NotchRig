import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginAppleMusic
@testable import PluginLyrics
@testable import PluginMediaCore
@testable import PluginSpotify

@MainActor
struct LyricsPluginTests {
  // MARK: Manifest

  @Test func manifestMatchesIssueContract() {
    let manifest = LyricsPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchhub.lyrics"))
    #expect(manifest.name == "Lyrics")
    #expect(manifest.category == .media)
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == nil)
    #expect(manifest.permissions.isEmpty)
  }

  // MARK: Event-Driven Sync & Zero Polling

  @Test func syncsLinesWithSingleSleeperAndZeroPollingWhenPausedOrFinished() async throws {
    let transport = ScriptedLyricsTransport { request in
      LyricsHTTPResponse(statusCode: 200, data: Self.syncedJSON(Self.threeLineLRC))
    }
    let hooks = RecordingWindowHooks()
    let fixture = LyricsFixture(transport: transport, windowHooks: hooks)
    try fixture.register()
    await settle()

    let model = try fixture.lyricsModel()
    #expect(fixture.clock.sleeperCount == 0, "idle player must schedule no timer")
    #expect(model.loadState == .idle)

    fixture.playSpotify("Song", position: 0)
    await settle()

    #expect(await transport.urls.count == 1)
    #expect(model.activeLineIndex == nil)
    #expect(model.activeLine == nil)
    #expect(!model.shouldShowCompactStrip)
    #expect(fixture.lyricsActivities.isEmpty)
    #expect(fixture.clock.sleeperCount == 1, "one sleeper waiting for line 0 at 10s")

    // Advance to line 0 (10s)
    await fixture.clock.advance(by: 10)
    #expect(model.activeLineIndex == 0)
    #expect(model.activeLine?.text == "First line")
    #expect(model.shouldShowCompactStrip)
    #expect(fixture.lyricsActivities.count == 1)
    let activity = try #require(fixture.lyricsActivities.first)
    #expect(activity.content == .text("First line"))
    #expect(activity.priority == .ambient)
    #expect(activity.relevantContexts == [.media])
    #expect(fixture.clock.sleeperCount == 1, "one sleeper waiting for line 1 at 20s")

    // Pause mid-song: timer must be dropped immediately and Live Activity / strip hidden.
    fixture.playSpotify("Song", position: 12, state: "Paused")
    await settle()
    #expect(model.activeLineIndex == 0)
    #expect(!model.shouldShowCompactStrip)
    #expect(fixture.lyricsActivities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0, "paused playback must hold zero sleepers")

    // Resume at 15s -> wakes up in 5s for line 1.
    fixture.playSpotify("Song", position: 15, state: "Playing")
    await settle()
    #expect(model.activeLineIndex == 0)
    #expect(fixture.clock.sleeperCount == 1)

    await fixture.clock.advance(by: 5)
    #expect(model.activeLineIndex == 1)
    #expect(model.activeLine?.text == "Second line")
    #expect(fixture.lyricsActivities.first?.content == .text("Second line"))
    #expect(fixture.clock.sleeperCount == 1)

    // Advance to final line (30s): zero sleepers after final line.
    await fixture.clock.advance(by: 10)
    #expect(model.activeLineIndex == 2)
    #expect(model.activeLine?.text == "Third line")
    #expect(fixture.clock.sleeperCount == 0, "final line must leave zero sleepers")
  }

  @Test func respectsPlaybackRateWhenSchedulingNextLine() async throws {
    let transport = ScriptedLyricsTransport { _ in
      LyricsHTTPResponse(statusCode: 200, data: Self.syncedJSON(Self.threeLineLRC))
    }
    let clock = TestClock()
    let store = InMemoryStore()
    let hub = NotchHub(store: store)
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let provider = StubMediaProvider(
      source: MediaSource(id: MediaSource.ID("rate"), name: "Rate", systemImage: "play"))

    try hub.plugins.register(StubMediaPlugin.self) {
      StubMediaPlugin(media: media, provider: provider)
    }
    try hub.plugins.register(LyricsPlugin.self) {
      LyricsPlugin(
        media: media, transport: transport, cacheDirectory: nil, clock: clock.mediaClock)
    }
    hub.plugins.setEnabled(true, for: LyricsPlugin.manifest.id)
    await settle()

    let track = MediaTrack(id: "rate-1", title: "Fast Song", artist: "Artist", duration: 120)
    provider.emit(
      .loaded(
        PlaybackSnapshot(
          source: provider.source.id, track: track, isPlaying: true, playbackRate: 2.0, elapsed: 0,
          at: clock.now)))
    await settle()

    let model = try #require(
      (hub.plugins.activePlugin(LyricsPlugin.manifest.id) as? LyricsPlugin)?.model)
    #expect(model.activeLineIndex == nil)
    #expect(clock.sleeperCount == 1)

    // At 2x speed, 10s track time elapses in 5s wall-clock time.
    await clock.advance(by: 4.9)
    #expect(model.activeLineIndex == nil)
    await clock.advance(by: 0.1)
    #expect(model.activeLineIndex == 0)

    // Next line is at 20s -> 5s wall-clock time away at 2x speed.
    await clock.advance(by: 5.0)
    #expect(model.activeLineIndex == 1)

    // Switch to 0.5x speed at 20s -> line at 30s is 20s wall-clock time away.
    provider.emit(
      .loaded(
        PlaybackSnapshot(
          source: provider.source.id, track: track, isPlaying: true, playbackRate: 0.5, elapsed: 20,
          at: clock.now)))
    await settle()
    await clock.advance(by: 10.0)
    #expect(model.activeLineIndex == 1)
    await clock.advance(by: 10.0)
    #expect(model.activeLineIndex == 2)
    #expect(clock.sleeperCount == 0)
  }

  @Test func instrumentalBreakHidesActiveLineAndStillSchedulesNextVerse() async throws {
    let lrc = """
      [00:05.00]Verse
      [00:10.00]
      [00:15.00]Chorus
      """
    let transport = ScriptedLyricsTransport { _ in
      LyricsHTTPResponse(statusCode: 200, data: Self.syncedJSON(lrc))
    }
    let hooks = RecordingWindowHooks()
    let fixture = LyricsFixture(transport: transport, windowHooks: hooks)
    try fixture.register()
    await settle()

    let model = try fixture.lyricsModel()
    fixture.playSpotify("BreakSong", position: 5)
    await settle()
    #expect(model.activeLine?.text == "Verse")
    #expect(model.shouldShowCompactStrip)
    #expect(fixture.lyricsActivities.count == 1)

    await fixture.clock.advance(by: 5)
    #expect(model.activeLineIndex == 1)
    #expect(model.activeLine == nil)
    #expect(!model.shouldShowCompactStrip)
    #expect(fixture.lyricsActivities.isEmpty)
    #expect(fixture.clock.sleeperCount == 1)

    await fixture.clock.advance(by: 5)
    #expect(model.activeLineIndex == 2)
    #expect(model.activeLine?.text == "Chorus")
    #expect(model.shouldShowCompactStrip)
    #expect(fixture.lyricsActivities.count == 1)
  }

  @Test(arguments: [
    ("plain", #"{"plainLyrics":"Line one\nLine two","instrumental":false}"#),
    ("instrumental", #"{"instrumental":true}"#),
    ("notFound", ""),
  ])
  func nonSyncedResultsScheduleZeroTimers(kind: String, body: String) async throws {
    let transport = ScriptedLyricsTransport { _ in
      kind == "notFound"
        ? LyricsHTTPResponse(statusCode: 404, data: Data())
        : LyricsHTTPResponse(statusCode: 200, data: Data(body.utf8))
    }
    let fixture = LyricsFixture(transport: transport)
    try fixture.register()
    await settle()

    fixture.playSpotify("Song-\(kind)", position: 0)
    await settle()

    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.lyricsActivities.isEmpty)
  }

  // MARK: Seeking, Caching, Source Switching

  @Test func clickingLineSeeksActivePlayerAndUpdatesImmediately() async throws {
    let transport = ScriptedLyricsTransport { _ in
      LyricsHTTPResponse(statusCode: 200, data: Self.syncedJSON(Self.threeLineLRC))
    }
    let fixture = LyricsFixture(transport: transport)
    try fixture.register()
    await settle()

    let model = try fixture.lyricsModel()
    fixture.playSpotify("SeekSong", position: 0)
    await settle()

    let target = try #require(model.syncedLyrics?.lines[1])
    model.seek(to: target)
    await settle()

    #expect(model.activeLineIndex == 1)
    #expect(model.activeLine?.text == "Second line")
    #expect(fixture.spotifyBridge.commandScripts == [SpotifyPlayer().script(for: .seek(to: 20))])
    #expect(fixture.clock.sleeperCount == 1)

    await fixture.clock.advance(by: 10)
    #expect(model.activeLineIndex == 2)
  }

  @Test func trackChangeCancelsStaleFetchAndCacheAvoidsDuplicateRequests() async throws {
    let transport = ScriptedLyricsTransport { url in
      let name =
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "track_name" })?.value ?? ""
      return LyricsHTTPResponse(
        statusCode: 200, data: Self.syncedJSON("[00:01.00]Lyrics for \(name)"))
    }
    let temp = try TemporaryFolder()
    let fixture = LyricsFixture(transport: transport, cacheDirectory: temp.url)
    try fixture.register()
    await settle()

    let model = try fixture.lyricsModel()
    await transport.setHolding(true)
    fixture.playSpotify("OldTrack", position: 2)
    await settle()
    #expect(await transport.urls.count == 1)

    fixture.playSpotify("NewTrack", position: 2)
    await settle()
    await transport.releaseAll()
    try await wait { model.activeLine?.text == "Lyrics for NewTrack" }

    #expect(model.activeLine?.text == "Lyrics for NewTrack")
    let requestsAfterSwitch = await transport.urls.count
    #expect(requestsAfterSwitch == 2)

    // Revisiting a cached track issues zero network requests.
    fixture.playSpotify("OtherTrack", position: 2)
    try await wait { model.activeLine?.text == "Lyrics for OtherTrack" }
    #expect(model.activeLine?.text == "Lyrics for OtherTrack")
    let countBeforeRevisit = await transport.urls.count

    fixture.playSpotify("NewTrack", position: 2)
    try await wait { model.activeLine?.text == "Lyrics for NewTrack" }
    #expect(model.activeLine?.text == "Lyrics for NewTrack")
    #expect(await transport.urls.count == countBeforeRevisit)

    // Explicit refresh bypasses cache.
    model.refresh()
    try await wait { model.syncedLyrics != nil }
    #expect(await transport.urls.count == countBeforeRevisit + 1)
  }

  @Test func switchingActiveSourceLoadsLyricsForNewSource() async throws {
    let transport = ScriptedLyricsTransport { url in
      let name =
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "track_name" })?.value ?? ""
      return LyricsHTTPResponse(
        statusCode: 200, data: Self.syncedJSON("[00:00.00]\(name) lyric"))
    }
    let fixture = LyricsFixture(transport: transport)
    try fixture.register()
    await settle()

    let model = try fixture.lyricsModel()
    fixture.playSpotify("SpotifySong", position: 1)
    await settle()
    #expect(model.activeLine?.text == "SpotifySong lyric")

    fixture.playMusic("MusicSong", position: 1)
    await settle()
    #expect(model.activeLine?.text == "MusicSong lyric")
    #expect(model.activeSource == MediaFixture.music)
  }

  // MARK: Preferences & Commands

  @Test func preferencesPersistAndCommandsToggleStripAndPopOut() async throws {
    let transport = ScriptedLyricsTransport { _ in
      LyricsHTTPResponse(statusCode: 200, data: Self.syncedJSON("[00:00.00]Hello"))
    }
    let hooks = RecordingWindowHooks()
    let store = InMemoryStore()
    let fixture = LyricsFixture(transport: transport, store: store, windowHooks: hooks)
    try fixture.register()
    await settle()

    let model = try fixture.lyricsModel()
    fixture.playSpotify("CommandSong", position: 0)
    await settle()

    #expect(fixture.commandTitles.contains("Show Lyrics Window"))
    #expect(fixture.commandTitles.contains("Hide Live Lyrics Strip"))
    #expect(fixture.commandTitles.contains("Refresh Lyrics"))

    try fixture.performCommand("Show Lyrics Window")
    #expect(model.isPopOutOpen)
    #expect(hooks.popOutVisibilityHistory.last == true)
    #expect(fixture.commandTitles.contains("Hide Lyrics Window"))

    model.handlePopOutClosed()
    #expect(!model.isPopOutOpen)
    #expect(fixture.commandTitles.contains("Show Lyrics Window"))

    try fixture.performCommand("Hide Live Lyrics Strip")
    #expect(!model.preferences.showsLiveStrip)
    #expect(!model.shouldShowCompactStrip)
    model.preferences.showsLiveActivity = false
    #expect(fixture.lyricsActivities.isEmpty)
    model.preferences.surfaceStyle = .classicBlack

    // Re-enabling reloads persisted preferences.
    fixture.hub.plugins.setEnabled(false, for: LyricsPlugin.manifest.id)
    fixture.hub.plugins.setEnabled(true, for: LyricsPlugin.manifest.id)
    await settle()
    let reloaded = try fixture.lyricsModel()
    #expect(!reloaded.preferences.showsLiveStrip)
    #expect(!reloaded.preferences.showsLiveActivity)
    #expect(reloaded.preferences.surfaceStyle == .classicBlack)
  }

  // MARK: Disabled & Teardown Guarantees

  @Test func disabledPluginMakesZeroRequestsAndNeverInstantiates() async throws {
    let store = InMemoryStore()
    let firstTransport = ScriptedLyricsTransport { _ in
      LyricsHTTPResponse(statusCode: 200, data: Self.syncedJSON(Self.threeLineLRC))
    }
    let first = LyricsFixture(transport: firstTransport, store: store)
    try first.register()
    first.hub.plugins.setEnabled(false, for: LyricsPlugin.manifest.id)

    let secondTransport = ScriptedLyricsTransport { _ in
      LyricsHTTPResponse(statusCode: 200, data: Self.syncedJSON(Self.threeLineLRC))
    }
    var hooksCreated = 0
    let second = LyricsFixture(
      transport: secondTransport, store: store,
      makeHooks: {
        hooksCreated += 1
        return RecordingWindowHooks()
      })
    try second.register(enabled: false)
    second.playSpotify("Ignored", position: 10)
    await settle()

    #expect(hooksCreated == 0)
    #expect(await secondTransport.urls.isEmpty)
    #expect(second.clock.sleeperCount == 0)
  }

  @Test func disablingStopsEverythingImmediatelyAndIgnoresLateResponses() async throws {
    weak var pluginRef: (any NotchPlugin)?
    let transport = ScriptedLyricsTransport { _ in
      LyricsHTTPResponse(statusCode: 200, data: Self.syncedJSON(Self.threeLineLRC))
    }
    let hooks = RecordingWindowHooks()
    let fixture = LyricsFixture(transport: transport, windowHooks: hooks)
    try fixture.register()
    await settle()

    pluginRef = fixture.hub.plugins.activePlugin(LyricsPlugin.manifest.id)
    #expect(pluginRef != nil)

    let model = try fixture.lyricsModel()
    model.togglePopOut()
    await transport.setHolding(true)
    fixture.playSpotify("InFlight", position: 0)
    await settle()
    #expect(await transport.urls.count == 1)

    fixture.hub.plugins.setEnabled(false, for: LyricsPlugin.manifest.id)
    #expect(hooks.closeAllCount == 1)
    #expect(fixture.lyricsActivities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(!fixture.commandTitles.contains { $0.contains("Lyrics") })

    await transport.releaseAll()
    fixture.playSpotify("AfterDisable", position: 15)
    await fixture.clock.advance(by: 60)
    await settle()

    #expect(pluginRef == nil, "disabled plugin instance must be released")
    #expect(await transport.urls.count == 1, "zero new requests after disable")
    #expect(fixture.lyricsActivities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  // MARK: Fixtures

  private nonisolated static let threeLineLRC = """
    [00:10.00]First line
    [00:20.00]Second line
    [00:30.00]Third line
    """

  private nonisolated static func syncedJSON(_ lrc: String) -> Data {
    struct Payload: Encodable {
      let syncedLyrics: String
      let instrumental = false
    }
    return (try? JSONEncoder().encode(Payload(syncedLyrics: lrc))) ?? Data()
  }
}

@MainActor
private final class LyricsFixture {
  /// Tracks only `LyricsModel` sleepers while providing the shared `now` timestamp to all plugins.
  let clock = TestClock()
  /// Isolates `ScriptedPlayerProvider`'s resync/readback timers from `LyricsModel` sleeper counts.
  private let providerClock = TestClock()
  let store: InMemoryStore
  let hub: NotchHub
  let media: MediaCoordinator
  let spotifyBridge = FakePlayerBridge()
  let musicBridge = FakePlayerBridge()
  let transport: ScriptedLyricsTransport
  let cacheDirectory: URL?
  let makeHooks: (() -> any LyricsWindowHooks)?

  var commandTitles: Set<String> { Set(hub.commands.search("").map(\.command.title)) }
  var lyricsActivities: [LiveActivity] {
    hub.activities.ranked
      .filter { $0.id.plugin == LyricsPlugin.manifest.id }
      .map(\.activity)
  }

  init(
    transport: ScriptedLyricsTransport,
    store: InMemoryStore = InMemoryStore(),
    cacheDirectory: URL? = nil,
    windowHooks: (any LyricsWindowHooks)? = nil,
    makeHooks: (() -> any LyricsWindowHooks)? = nil
  ) {
    self.store = store
    hub = NotchHub(store: store)
    let sharedClock = clock
    let isolatedProviderClock = providerClock
    let providerMediaClock = MediaClock(
      now: { sharedClock.now },
      sleep: { try await isolatedProviderClock.sleep($0) }
    )
    media = MediaCoordinator(clock: providerMediaClock) { _ in Data() }
    musicBridge.isRunning = true
    self.transport = transport
    self.cacheDirectory = cacheDirectory
    if let makeHooks {
      self.makeHooks = makeHooks
    } else if let windowHooks {
      self.makeHooks = { windowHooks }
    } else {
      self.makeHooks = nil
    }
  }

  func register(enabled: Bool = true) throws {
    let sharedClock = clock
    let isolatedProviderClock = providerClock
    let providerMediaClock = MediaClock(
      now: { sharedClock.now },
      sleep: { try await isolatedProviderClock.sleep($0) }
    )
    try hub.plugins.register(SpotifyPlugin.self) { [self] in
      SpotifyPlugin(media: media, clock: providerMediaClock) { [self] in spotifyBridge }
    }
    try hub.plugins.register(AppleMusicPlugin.self) { [self] in
      AppleMusicPlugin(media: media, clock: providerMediaClock) { [self] in musicBridge }
    }
    let hooksFactory: (@MainActor (LyricsModel) -> any LyricsWindowHooks)? =
      makeHooks.map { factory in { @MainActor _ in factory() } }
    try hub.plugins.register(LyricsPlugin.self) { [self] in
      LyricsPlugin(
        media: media,
        transport: transport,
        cacheDirectory: cacheDirectory,
        clock: clock.mediaClock,
        makeWindowHooks: hooksFactory
      )
    }
    if enabled {
      hub.plugins.setEnabled(true, for: LyricsPlugin.manifest.id)
    }
  }

  func lyricsModel() throws -> LyricsModel {
    let plugin = try #require(
      hub.plugins.activePlugin(LyricsPlugin.manifest.id) as? LyricsPlugin)
    return try #require(plugin.model)
  }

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

private actor ScriptedLyricsTransport: LyricsHTTPTransport {
  private let handler: @Sendable (URL) -> LyricsHTTPResponse
  private(set) var urls: [URL] = []
  private var isHolding = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init(handler: @escaping @Sendable (URL) -> LyricsHTTPResponse) {
    self.handler = handler
  }

  func setHolding(_ holding: Bool) {
    isHolding = holding
  }

  func releaseAll() {
    isHolding = false
    let pending = waiters
    waiters.removeAll()
    for waiter in pending {
      waiter.resume()
    }
  }

  func get(_ url: URL, headers: [String: String]) async throws -> LyricsHTTPResponse {
    urls.append(url)
    if isHolding {
      await withCheckedContinuation { continuation in
        waiters.append(continuation)
      }
    }
    return handler(url)
  }
}

@MainActor
private final class RecordingWindowHooks: LyricsWindowHooks {
  private(set) var updateStripCount = 0
  private(set) var popOutVisibilityHistory: [Bool] = []
  private(set) var closeAllCount = 0

  func updateStrip() {
    updateStripCount += 1
  }

  func setPopOutVisible(_ isVisible: Bool) {
    popOutVisibilityHistory.append(isVisible)
  }

  func closeAll() {
    closeAllCount += 1
  }
}

@MainActor
private final class StubMediaProvider: MediaProvider {
  let source: MediaSource
  private var onChange: (@MainActor (MediaProviderState) -> Void)?

  init(source: MediaSource) {
    self.source = source
  }

  func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    self.onChange = onChange
  }

  func stop() {
    onChange = nil
  }

  func send(_ command: PlaybackCommand) async throws {}

  func emit(_ state: MediaProviderState) {
    onChange?(state)
  }
}

@MainActor
private final class StubMediaPlugin: NotchPlugin {
  static let manifest = PluginManifest(
    id: PluginID("test.stub-media"),
    name: "Stub Media",
    summary: "Test media provider.",
    category: .media,
    systemImage: "play"
  )

  private let media: MediaCoordinator
  private let provider: StubMediaProvider

  init(media: MediaCoordinator, provider: StubMediaProvider) {
    self.media = media
    self.provider = provider
  }

  func start(context: PluginContext) {
    media.attach(provider, context: context)
  }

  func stop() {
    media.detach(provider.source.id)
  }
}
