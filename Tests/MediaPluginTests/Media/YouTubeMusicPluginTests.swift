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

@MainActor
private final class FakeYouTubeMusicBridge: YouTubeMusicBridge {
  var running: [YouTubeMusicBrowser] = []
  var accessByBrowser: [YouTubeMusicBrowser: AutomationAccess] = [:]
  var answerByBrowser: [YouTubeMusicBrowser: AutomationAccess] = [:]
  var stateOutput = #"{"status":"noTab"}"#
  var commandError: MediaError?
  var launchError: MediaError?
  var isHolding = false

  private(set) var promptCount = 0
  private(set) var stateReadCount = 0
  private(set) var executedScripts: [YouTubeMusicCommandScript] = []
  private(set) var openedBrowsers: [YouTubeMusicBrowser?] = []
  private(set) var isObserving = false
  private var onEvent: (@MainActor (YouTubeMusicBrowserEvent) -> Void)?
  private var held: [CheckedContinuation<Void, Never>] = []

  func emit(_ event: YouTubeMusicBrowserEvent) {
    onEvent?(event)
  }

  func release() {
    isHolding = false
    let continuations = held
    held.removeAll()
    for continuation in continuations {
      continuation.resume()
    }
  }

  func runningBrowsers() -> [YouTubeMusicBrowser] {
    running
  }

  func startObserving(_ onEvent: @escaping @MainActor (YouTubeMusicBrowserEvent) -> Void) {
    isObserving = true
    self.onEvent = onEvent
  }

  func stopObserving() {
    isObserving = false
    onEvent = nil
  }

  func automationAccess(
    for browser: YouTubeMusicBrowser,
    askingUser: Bool
  ) async -> AutomationAccess {
    let current = accessByBrowser[browser] ?? .granted
    if askingUser, current == .undetermined {
      promptCount += 1
      await waitWhileHolding()
      let decision = answerByBrowser[browser] ?? .granted
      accessByBrowser[browser] = decision
      return decision
    }
    return current
  }

  func run(_ script: YouTubeMusicCommandScript) async throws -> String {
    executedScripts.append(script)
    let isStateRead = script.arguments.first?.contains("mediaSession.metadata") ?? false
    if isStateRead {
      stateReadCount += 1
    }
    await waitWhileHolding()
    if !isStateRead, let commandError {
      throw commandError
    }
    return stateOutput
  }

  func openYouTubeMusic(in browser: YouTubeMusicBrowser?) async throws {
    if let launchError {
      throw launchError
    }
    openedBrowsers.append(browser)
  }

  private func waitWhileHolding() async {
    guard isHolding else { return }
    await withCheckedContinuation { held.append($0) }
  }
}

@MainActor
private final class FakeMiniPlayer: MiniPlayerControlling {
  private(set) var startCount = 0
  private(set) var closeCount = 0
  private(set) var isOpen = false

  func start() {
    startCount += 1
    isOpen = true
  }

  func close() {
    closeCount += 1
    isOpen = false
  }
}

@MainActor
private final class FakePluginTransport: MediaRemoteAdapterTransport {
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private(set) var isRunning = false
  private(set) var commands: [[String]] = []
  private var onEvent: (@MainActor (MediaRemoteAdapterStreamEvent) -> Void)?

  func emit(_ event: MediaRemoteAdapterStreamEvent) {
    onEvent?(event)
  }

  func startStream(
    configuration: MediaRemoteAdapterConfiguration,
    onEvent: @escaping @MainActor (MediaRemoteAdapterStreamEvent) -> Void
  ) throws {
    startCount += 1
    isRunning = true
    self.onEvent = onEvent
  }

  func runCommand(
    configuration: MediaRemoteAdapterConfiguration,
    arguments: [String]
  ) async throws -> BoundedSubprocess.Result {
    commands.append(arguments)
    return BoundedSubprocess.Result(status: 0, output: "", errorOutput: "")
  }

  func stopAllSynchronously() {
    stopCount += 1
    isRunning = false
    onEvent = nil
  }
}

@MainActor
struct YouTubeMusicPluginTests {
  private let ytSource = YouTubeMusicProvider.defaultSource.id
  private let pluginID = YouTubeMusicPlugin.manifest.id

  private func makeValidAdapter(in folder: TemporaryFolder) throws -> (
    script: String, framework: String
  ) {
    let scriptURL = try folder.file("mediaremote-adapter.pl", "#!/usr/bin/perl\n")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o644],
      ofItemAtPath: scriptURL.path
    )
    let frameworkURL = URL(fileURLWithPath: folder.path("MediaRemoteAdapter.framework"))
    try FileManager.default.createDirectory(at: frameworkURL, withIntermediateDirectories: true)
    try Data("binary".utf8).write(to: frameworkURL.appending(path: "MediaRemoteAdapter"))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: frameworkURL.path
    )
    return (scriptURL.path, frameworkURL.path)
  }

  // MARK: Manifest & defaults

  @Test func manifestAndDefaultSettingsAreMinimal() throws {
    let manifest = YouTubeMusicPlugin.manifest
    #expect(manifest.isEnabledByDefault)
    #expect(manifest.permissions == [.automation])
    #expect(manifest.category == .media)

    let defaults = YouTubeMusicSettings.Values()
    #expect(!defaults.isMiniPlayerEnabled)
    #expect(defaults.miniPlayerEdge == .dock)
    #expect(!defaults.isMediaRemoteFallbackEnabled)
    #expect(defaults.browserPreference == .automatic)
  }

  @Test func settingsDecoderFallsBackFieldByField() throws {
    let damaged = Data(
      #"{"browserPreference":"netscape","isMiniPlayerEnabled":true,"miniPlayerEdge":"invalid","isMediaRemoteFallbackEnabled":true}"#
        .utf8
    )
    let decoded = try JSONDecoder().decode(YouTubeMusicSettings.Values.self, from: damaged)
    #expect(decoded.browserPreference == .automatic)
    #expect(decoded.isMiniPlayerEnabled)
    #expect(decoded.miniPlayerEdge == .dock)
    #expect(decoded.isMediaRemoteFallbackEnabled)
    #expect(decoded.mediaRemoteScriptPath.isEmpty)
  }

  // MARK: Permissions & idle polling

  @Test func startNeverPromptsAndLeavesNoPollingWhenIdleOrPaused() async throws {
    let clock = TestClock()
    let store = InMemoryStore()
    let hub = NotchRig(store: store)
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = FakeYouTubeMusicBridge()
    bridge.running = [.safari]
    bridge.accessByBrowser = [.safari: .undetermined]
    let transport = FakePluginTransport()

    try hub.plugins.register(YouTubeMusicPlugin.self) {
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { bridge },
        makeTransport: { transport }
      )
    }
    await settle()

    #expect(media.session(ytSource)?.state == .needsAccess(isDenied: false))
    #expect(bridge.promptCount == 0)
    #expect(bridge.executedScripts.isEmpty)
    #expect(clock.sleeperCount == 0)
    #expect(transport.startCount == 0)

    media.refresh(ytSource)
    await settle()
    #expect(bridge.promptCount == 0)
    #expect(clock.sleeperCount == 0)

    bridge.accessByBrowser = [.safari: .granted]
    bridge.stateOutput = #"{"status":"paused","title":"Song","duration":200,"elapsed":30}"#
    media.refresh(ytSource)
    await settle()
    let reads = bridge.stateReadCount
    await clock.advance(by: 3600)
    #expect(bridge.stateReadCount == reads)
    #expect(clock.sleeperCount == 0)
  }

  @Test func connectPromptsOnlyOnUserActionAndPlayingResyncsAdaptively() async throws {
    let clock = TestClock()
    let hub = NotchRig(store: InMemoryStore())
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = FakeYouTubeMusicBridge()
    bridge.running = [.chrome]
    bridge.accessByBrowser = [.chrome: .undetermined]
    bridge.answerByBrowser = [.chrome: .granted]
    bridge.stateOutput =
      #"{"status":"playing","title":"Song","videoId":"v1","duration":200,"elapsed":190}"#

    try hub.plugins.register(YouTubeMusicPlugin.self) {
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { bridge },
        makeTransport: { FakePluginTransport() }
      )
    }
    await settle()
    #expect(bridge.promptCount == 0)

    media.connect(ytSource)
    await settle()
    #expect(bridge.promptCount == 1)
    #expect(media.session(ytSource)?.snapshot?.track.title == "Song")
    let reads = bridge.stateReadCount

    await clock.advance(by: 11)
    #expect(bridge.stateReadCount == reads + 1)
  }

  @Test func permissionGrantAfterDisableIsDiscarded() async throws {
    let clock = TestClock()
    let hub = NotchRig(store: InMemoryStore())
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = FakeYouTubeMusicBridge()
    bridge.running = [.safari]
    bridge.accessByBrowser = [.safari: .undetermined]
    bridge.answerByBrowser = [.safari: .granted]

    try hub.plugins.register(YouTubeMusicPlugin.self) {
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { bridge },
        makeTransport: { FakePluginTransport() }
      )
    }
    await settle()
    bridge.isHolding = true
    media.send(.play, to: ytSource)
    await settle()
    #expect(bridge.promptCount == 1)

    hub.plugins.setEnabled(false, for: pluginID)
    bridge.release()
    await settle()
    #expect(bridge.executedScripts.isEmpty)
  }

  // MARK: Commands & deactivation

  @Test func commandsPredictOptimisticallyAndResyncAfterSettling() async throws {
    let clock = TestClock()
    let hub = NotchRig(store: InMemoryStore())
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = FakeYouTubeMusicBridge()
    bridge.running = [.safari]
    bridge.stateOutput =
      #"{"status":"playing","title":"Song","videoId":"v1","duration":200,"elapsed":10}"#

    try hub.plugins.register(YouTubeMusicPlugin.self) {
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { bridge },
        makeTransport: { FakePluginTransport() }
      )
    }
    await settle()
    let reads = bridge.stateReadCount

    media.send(.pause, to: ytSource)
    media.send(.seek(to: 90), to: ytSource)
    await settle()

    #expect(media.session(ytSource)?.isPlaying == false)
    #expect(media.session(ytSource)?.snapshot?.elapsed(at: clock.now) == 90)
    #expect(bridge.stateReadCount == reads)

    bridge.stateOutput =
      #"{"status":"paused","title":"Song","videoId":"v1","duration":200,"elapsed":91}"#
    await clock.advance(by: YouTubeMusicProvider.settlingTime)
    #expect(bridge.stateReadCount == reads + 1)
    #expect(media.session(ytSource)?.snapshot?.elapsed(at: clock.now) == 91)
  }

  @Test func unreadableBrowserRetriesWithBackoffThenDropsStalePlayingState() async throws {
    let clock = TestClock()
    let hub = NotchRig(store: InMemoryStore())
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = FakeYouTubeMusicBridge()
    bridge.running = [.safari]
    bridge.stateOutput =
      #"{"status":"playing","title":"Song","videoId":"v1","duration":600,"elapsed":10}"#

    try hub.plugins.register(YouTubeMusicPlugin.self) {
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { bridge },
        makeTransport: { FakePluginTransport() }
      )
    }
    await settle()
    #expect(media.session(ytSource)?.isPlaying == true)
    let reads = bridge.stateReadCount

    // A transient failure (empty output) must not end resyncing or freeze a "playing" state.
    bridge.stateOutput = ""
    await clock.advance(by: YouTubeMusicProvider.resyncInterval)
    #expect(bridge.stateReadCount == reads + 1)
    await clock.advance(by: YouTubeMusicProvider.minimumResyncInterval)
    #expect(bridge.stateReadCount == reads + 2)

    // The browser recovers: the loop is still alive and picks the state up again.
    bridge.stateOutput =
      #"{"status":"paused","title":"Song","videoId":"v1","duration":600,"elapsed":40}"#
    await clock.advance(by: YouTubeMusicProvider.minimumResyncInterval * 2)
    #expect(bridge.stateReadCount == reads + 3)
    #expect(media.session(ytSource)?.isPlaying == false)

    // Persistent failures end in idle instead of a stale snapshot, and polling stops.
    bridge.stateOutput =
      #"{"status":"playing","title":"Song","videoId":"v1","duration":600,"elapsed":50}"#
    media.refresh(ytSource)
    await settle()
    #expect(media.session(ytSource)?.isPlaying == true)
    bridge.stateOutput = ""
    for _ in 0..<YouTubeMusicProvider.maximumConsecutiveReadFailures {
      await clock.advance(by: YouTubeMusicProvider.resyncInterval)
    }
    #expect(media.session(ytSource)?.snapshot == nil)
    #expect(clock.sleeperCount == 0)
  }

  @Test func deactivationPerformsSinglePassiveReadWhenGranted() async throws {
    let clock = TestClock()
    let hub = NotchRig(store: InMemoryStore())
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = FakeYouTubeMusicBridge()
    bridge.running = [.safari]
    bridge.stateOutput = #"{"status":"paused","title":"Song","duration":180,"elapsed":10}"#

    try hub.plugins.register(YouTubeMusicPlugin.self) {
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { bridge },
        makeTransport: { FakePluginTransport() }
      )
    }
    await settle()
    let reads = bridge.stateReadCount

    bridge.emit(.deactivated(.safari))
    await settle()
    #expect(bridge.stateReadCount == reads + 1)
    #expect(clock.sleeperCount == 1, "only the paused Live Activity waits to expire")
    await clock.advance(by: 3600)
    #expect(bridge.stateReadCount == reads + 1)
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Fallback composition & ignored bundles

  @Test func fallbackPrecedenceAndIgnoredDedicatedPlayers() async throws {
    let folder = try TemporaryFolder()
    let adapter = try makeValidAdapter(in: folder)
    let clock = TestClock()
    let hub = NotchRig(store: InMemoryStore())
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = FakeYouTubeMusicBridge()
    bridge.running = []
    let transport = FakePluginTransport()

    try hub.plugins.register(SpotifyPlugin.self) {
      SpotifyPlugin(media: media, clock: clock.mediaClock) { FakePlayerBridge() }
    }
    try hub.plugins.register(YouTubeMusicPlugin.self) {
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { bridge },
        makeTransport: { transport }
      )
    }
    await settle()

    let plugin = try #require(hub.plugins.activePlugin(pluginID) as? YouTubeMusicPlugin)
    let settings = try #require(plugin.settings)
    #expect(transport.startCount == 0)

    settings.values.mediaRemoteScriptPath = adapter.script
    settings.values.mediaRemoteFrameworkPath = adapter.framework
    settings.values.isMediaRemoteFallbackEnabled = true
    await settle()
    #expect(transport.startCount == 1)

    // Spotify is attached as a dedicated plugin, so fallback ignores its bundle identifier.
    transport.emit(
      .line(
        #"{"type":"data","diff":false,"payload":{"title":"Ignored Spotify","playing":true,"bundleIdentifier":"com.spotify.client"}}"#
      )
    )
    #expect(media.session(ytSource)?.snapshot == nil)

    // Disabling Spotify allows the fallback to cover Spotify playback.
    hub.plugins.setEnabled(false, for: SpotifyPlugin.manifest.id)
    transport.emit(
      .line(
        #"{"type":"data","diff":false,"payload":{"title":"Fallback Song","playing":true,"bundleIdentifier":"com.spotify.client"}}"#
      )
    )
    #expect(media.session(ytSource)?.snapshot?.track.title == "Fallback Song")
    #expect(media.session(ytSource)?.snapshot?.source == ytSource)

    // Commands route to the fallback adapter while it owns playback.
    media.send(.next, to: ytSource)
    await settle()
    #expect(transport.commands.last?.suffix(2) == ["send", "4"])

    // When the YouTube Music browser tab starts playing, primary takes over and stops the adapter.
    bridge.running = [.safari]
    bridge.stateOutput =
      #"{"status":"playing","title":"YTM Track","videoId":"yt1","duration":180,"elapsed":5}"#
    bridge.emit(.launched(.safari))
    await clock.advance(by: YouTubeMusicProvider.settlingTime)
    await settle()
    #expect(media.session(ytSource)?.snapshot?.track.title == "YTM Track")
    #expect(!transport.isRunning)
    #expect(transport.stopCount >= 1)
  }

  // MARK: Deterministic start/stop & leak check

  @Test func disablingStopsObserversSubprocessesMiniPlayerAndReleasesInstance() async throws {
    let folder = try TemporaryFolder()
    let adapter = try makeValidAdapter(in: folder)
    let clock = TestClock()
    let hub = NotchRig(store: InMemoryStore())
    let media = MediaCoordinator(clock: clock.mediaClock) { _ in Data() }
    let bridge = FakeYouTubeMusicBridge()
    bridge.running = [.safari]
    bridge.stateOutput = #"{"status":"paused","title":"Song","duration":180,"elapsed":10}"#
    let transport = FakePluginTransport()
    let miniPlayer = FakeMiniPlayer()

    try hub.plugins.register(YouTubeMusicPlugin.self) {
      YouTubeMusicPlugin(
        media: media,
        clock: clock.mediaClock,
        makeBridge: { bridge },
        makeTransport: { transport },
        makeMiniPlayer: { _, _, _, _ in miniPlayer }
      )
    }
    await settle()

    weak let weakPlugin = hub.plugins.activePlugin(pluginID)
    do {
      let plugin = try #require(weakPlugin as? YouTubeMusicPlugin)
      plugin.settings?.values.mediaRemoteScriptPath = adapter.script
      plugin.settings?.values.mediaRemoteFrameworkPath = adapter.framework
      plugin.settings?.values.isMediaRemoteFallbackEnabled = true
    }
    await settle()

    #expect(bridge.isObserving)
    #expect(transport.isRunning)
    #expect(miniPlayer.isOpen)

    hub.plugins.setEnabled(false, for: pluginID)
    #expect(!bridge.isObserving)
    #expect(!transport.isRunning)
    #expect(!miniPlayer.isOpen)
    #expect(miniPlayer.closeCount == 1)
    #expect(media.session(ytSource) == nil)
    #expect(hub.activities.ranked.isEmpty)

    await settle()
    #expect(weakPlugin == nil)
    #expect(clock.sleeperCount == 0)

    let reads = bridge.stateReadCount
    let prompts = bridge.promptCount
    bridge.emit(.launched(.chrome))
    transport.emit(
      .line(#"{"type":"data","diff":false,"payload":{"title":"Late Track","playing":true}}"#)
    )
    await clock.advance(by: 24 * 3600)
    #expect(bridge.stateReadCount == reads)
    #expect(bridge.promptCount == prompts)
    #expect(media.session(ytSource) == nil)
    #expect(hub.activities.ranked.isEmpty)
  }

  // MARK: Mini-player geometry

  @Test func miniPlayerGeometryPlacesBesideDockAndClampsToVisibleFrame() {
    let bottomDock = MiniPlayerScreen(
      frame: MiniPlayerRect(x: 0, y: 0, width: 1440, height: 900),
      visibleFrame: MiniPlayerRect(x: 0, y: 64, width: 1440, height: 811)
    )
    let bottomFrame = MiniPlayerGeometry.frame(for: .dock, on: bottomDock)
    #expect(bottomFrame.minY == 64 + MiniPlayerGeometry.defaultMargin)
    #expect(bottomFrame.midX == 720)

    let leftDock = MiniPlayerScreen(
      frame: MiniPlayerRect(x: 0, y: 0, width: 1440, height: 900),
      visibleFrame: MiniPlayerRect(x: 72, y: 0, width: 1368, height: 875)
    )
    let leftFrame = MiniPlayerGeometry.frame(for: .dock, on: leftDock)
    #expect(leftFrame.minX == 72 + MiniPlayerGeometry.defaultMargin)

    let rightDock = MiniPlayerScreen(
      frame: MiniPlayerRect(x: 0, y: 0, width: 1440, height: 900),
      visibleFrame: MiniPlayerRect(x: 0, y: 0, width: 1368, height: 875)
    )
    let rightFrame = MiniPlayerGeometry.frame(for: .dock, on: rightDock)
    #expect(rightFrame.maxX == 1368 - MiniPlayerGeometry.defaultMargin)

    let tiny = MiniPlayerScreen(
      frame: MiniPlayerRect(x: 0, y: 0, width: 200, height: 50),
      visibleFrame: MiniPlayerRect(x: 0, y: 0, width: 200, height: 50)
    )
    let clamped = MiniPlayerGeometry.frame(for: .topRight, on: tiny)
    #expect(clamped.minX >= 0)
    #expect(clamped.maxX <= 200)
    #expect(clamped.minY >= 0)
    #expect(clamped.maxY <= 50)
  }
}
