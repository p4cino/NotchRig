import Foundation
import NotchPluginSDK
import PluginMediaCore

/// Provides YouTube Music playback state and control from supported macOS browsers.
@MainActor
public final class YouTubeMusicProvider: MediaQueueProvider {
  public static let defaultSource = MediaSource(
    id: MediaSource.ID("youtube-music"),
    name: "YouTube Music",
    systemImage: "play.circle"
  )
  public static let resyncInterval: TimeInterval = 30
  public static let minimumResyncInterval: TimeInterval = 5
  public static let settlingTime: TimeInterval = 1.5
  /// Consecutive unreadable results tolerated (with backoff) before the stale state is dropped.
  public static let maximumConsecutiveReadFailures = 3

  public var source: MediaSource { Self.defaultSource }
  public var canPlayQueuedTrack: Bool { true }

  private let bridge: any YouTubeMusicBridge
  private let context: PluginContext
  private let clock: MediaClock
  private var browserPreference: BrowserPreference
  private var activeBrowser: YouTubeMusicBrowser?
  private var onChange: (@MainActor (MediaProviderState) -> Void)?
  private var onQueueChange: (@MainActor ([MediaTrack]) -> Void)?
  private var state = MediaProviderState.notRunning
  private var queue: [MediaTrack] = []
  private var queueDOMIndices: [Int] = []
  private var resyncTask: Task<Void, Never>?
  private var currentGeneration: UInt64 = 0
  private var consecutiveReadFailures = 0

  public init(
    bridge: any YouTubeMusicBridge,
    context: PluginContext,
    clock: MediaClock = .system,
    browserPreference: BrowserPreference = .automatic
  ) {
    self.bridge = bridge
    self.context = context
    self.clock = clock
    self.browserPreference = browserPreference
  }

  public func setBrowserPreference(_ preference: BrowserPreference) {
    guard preference != browserPreference else { return }
    currentGeneration &+= 1
    resyncTask?.cancel()
    resyncTask = nil
    browserPreference = preference
    activeBrowser = resolveInitialBrowser()
    guard onChange != nil else { return }
    update(activeBrowser == nil ? .notRunning : .idle)
    refresh()
  }

  // MARK: Lifecycle

  public func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    currentGeneration &+= 1
    resyncTask?.cancel()
    resyncTask = nil
    self.onChange = onChange
    bridge.startObserving { [weak self] event in
      self?.handle(event)
    }
    activeBrowser = resolveInitialBrowser()
    state = activeBrowser == nil ? .notRunning : .idle
    onChange(state)
    refresh()
  }

  public func stop() {
    currentGeneration &+= 1
    onChange = nil
    onQueueChange = nil
    queue = []
    queueDOMIndices = []
    bridge.stopObserving()
    resyncTask?.cancel()
    resyncTask = nil
    activeBrowser = nil
  }

  public func observeQueue(onChange: @escaping @MainActor ([MediaTrack]) -> Void) {
    self.onQueueChange = onChange
    if !queue.isEmpty {
      onChange(queue)
    }
  }

  /// Queue extraction piggybacks on `stateScript`, so visibility changes need no extra polling.
  public func queueVisibilityDidChange(isVisible: Bool) {}

  public func playQueuedTrack(_ track: MediaTrack, at index: Int) async throws {
    guard index >= 0, index < queue.count, index < queueDOMIndices.count,
      queue[index].id == track.id
    else {
      throw MediaError.commandFailed(L10n.string("Queued track is no longer available."))
    }
    let domIndex = queueDOMIndices[index]
    guard let browser = targetBrowser() else {
      throw MediaError.playerNotRunning
    }
    guard let script = YouTubeMusicScript.playQueueItemScript(at: domIndex, in: browser) else {
      throw MediaError.commandFailed(L10n.string("Invalid queue item index."))
    }
    let generation = currentGeneration
    try await requireAccess(for: browser, generation: generation)
    try Task.checkCancellation()
    guard generation == currentGeneration else { throw CancellationError() }

    activeBrowser = browser
    resyncTask?.cancel()
    resyncTask = nil

    do {
      let output = try await bridge.run(script)
      guard generation == currentGeneration else { return }
      let status = YouTubeMusicParser.parseCommandStatus(output)
      if status != "ok" {
        refresh()
        throw MediaError.commandFailed(
          L10n.format(
            "Queued track could not be played (%@).",
            status ?? L10n.string("unrecognized response")))
      }
    } catch {
      guard generation == currentGeneration else { throw error }
      if !(error is CancellationError) {
        refresh()
      }
      throw error
    }

    guard !Task.isCancelled, generation == currentGeneration else { return }
    scheduleResync(after: Self.settlingTime)
  }

  public func refresh() {
    scheduleResync(after: 0)
  }

  // MARK: User actions

  public func connect() async throws {
    guard let browser = targetBrowser() else {
      throw MediaError.playerNotRunning
    }
    let generation = currentGeneration
    try await requireAccess(for: browser, generation: generation)
    guard !Task.isCancelled, generation == currentGeneration, onChange != nil else { return }
    activeBrowser = browser
    refresh()
  }

  public func launch() async throws {
    try await bridge.openYouTubeMusic(in: browserPreference.specificBrowser)
  }

  public func send(_ command: PlaybackCommand) async throws {
    guard let browser = targetBrowser() else {
      throw MediaError.playerNotRunning
    }
    let generation = currentGeneration
    try await requireAccess(for: browser, generation: generation)
    try Task.checkCancellation()
    guard generation == currentGeneration else { throw CancellationError() }

    activeBrowser = browser
    resyncTask?.cancel()
    resyncTask = nil
    predictEffect(of: command)

    do {
      _ = try await bridge.run(YouTubeMusicScript.script(for: command, in: browser))
    } catch {
      guard generation == currentGeneration else { throw error }
      if !(error is CancellationError) {
        refresh()
      }
      throw error
    }

    guard !Task.isCancelled, generation == currentGeneration else { return }
    scheduleResync(after: Self.settlingTime)
  }

  private func requireAccess(for browser: YouTubeMusicBrowser, generation: UInt64) async throws {
    var result = AutomationAccess.undetermined
    let isGranted = try await context.requestAccess(to: .automation) { [bridge] in
      result = await bridge.automationAccess(for: browser, askingUser: true)
      return result == .granted
    }
    guard generation == currentGeneration else {
      throw CancellationError()
    }
    guard isGranted else {
      if result == .denied, isBrowserRunning(browser) {
        update(.needsAccess(isDenied: true))
      }
      throw MediaError.accessDenied
    }
  }

  private func predictEffect(of command: PlaybackCommand) {
    guard var snapshot = state.snapshot else { return }
    switch command {
    case .play:
      snapshot.setPlaying(true, at: clock.now())
    case .pause:
      snapshot.setPlaying(false, at: clock.now())
    case .seek(let elapsed):
      snapshot.seek(to: elapsed, at: clock.now())
    case .next, .previous:
      return
    }
    update(.loaded(snapshot))
  }

  // MARK: Events

  private func handle(_ event: YouTubeMusicBrowserEvent) {
    guard onChange != nil else { return }
    switch event {
    case .launched(let browser):
      guard matchesPreference(browser) else { return }
      if activeBrowser == nil {
        activeBrowser = browser
        if state == .notRunning {
          update(.idle)
        }
        scheduleResync(after: Self.settlingTime)
      } else if state.snapshot == nil {
        scheduleResync(after: Self.settlingTime)
      }
    case .terminated(let browser):
      guard matchesPreference(browser) else { return }
      if activeBrowser == browser {
        resyncTask?.cancel()
        resyncTask = nil
        if let next = nextRunningBrowser(excluding: browser) {
          activeBrowser = next
          update(.idle)
          refresh()
        } else {
          activeBrowser = nil
          update(.notRunning)
        }
      } else if activeBrowser == nil {
        if let next = nextRunningBrowser(excluding: browser) {
          activeBrowser = next
          update(.idle)
          refresh()
        } else {
          update(.notRunning)
        }
      }
    case .deactivated(let browser):
      guard matchesPreference(browser) else { return }
      refresh()
    }
  }

  // MARK: Resynchronization

  private func scheduleResync(after delay: TimeInterval) {
    resyncTask?.cancel()
    resyncTask = nil
    consecutiveReadFailures = 0
    guard onChange != nil, !runningCandidateBrowsers().isEmpty else { return }
    let generation = currentGeneration
    resyncTask = context.run { [weak self, clock] in
      var delay = delay
      while true {
        if delay > 0 {
          do {
            try await clock.sleep(delay)
          } catch {
            return
          }
        }
        guard !Task.isCancelled,
          let self,
          generation == self.currentGeneration,
          self.onChange != nil
        else {
          return
        }
        guard let next = await self.resync(expectedGeneration: generation) else {
          return
        }
        delay = next
      }
    }
  }

  /// Reads the active browser state once. Returns the next delay only when playing with access.
  private func resync(expectedGeneration: UInt64) async -> TimeInterval? {
    let candidates = orderedCandidates()
    guard !candidates.isEmpty else {
      activeBrowser = nil
      update(.notRunning)
      return nil
    }

    var firstUndeterminedBrowser: YouTubeMusicBrowser?
    var firstDeniedBrowser: YouTubeMusicBrowser?
    var sawGrantedNoTab = false
    var grantedIdleBrowser: YouTubeMusicBrowser?
    var sawTransientFailure = false

    for browser in candidates {
      let access = await bridge.automationAccess(for: browser, askingUser: false)
      guard !Task.isCancelled, expectedGeneration == currentGeneration, onChange != nil else {
        return nil
      }

      switch access {
      case .undetermined:
        if firstUndeterminedBrowser == nil {
          firstUndeterminedBrowser = browser
        }
        continue
      case .denied:
        if firstDeniedBrowser == nil {
          firstDeniedBrowser = browser
        }
        continue
      case .granted:
        break
      }

      let output: String
      do {
        output = try await bridge.run(YouTubeMusicScript.stateScript(in: browser))
      } catch MediaError.accessDenied {
        guard !Task.isCancelled, expectedGeneration == currentGeneration, onChange != nil else {
          return nil
        }
        if firstDeniedBrowser == nil {
          firstDeniedBrowser = browser
        }
        continue
      } catch {
        guard !Task.isCancelled, expectedGeneration == currentGeneration, onChange != nil else {
          return nil
        }
        sawTransientFailure = true
        continue
      }

      guard !Task.isCancelled, expectedGeneration == currentGeneration, onChange != nil else {
        return nil
      }

      guard let reading = YouTubeMusicParser.parse(output) else {
        sawTransientFailure = true
        continue
      }

      switch reading.status {
      case .noTab:
        sawGrantedNoTab = true
        continue
      case .idle:
        if grantedIdleBrowser == nil {
          grantedIdleBrowser = browser
        }
        continue
      case .playing, .paused:
        consecutiveReadFailures = 0
        activeBrowser = browser
        let snapshot = YouTubeMusicParser.snapshot(
          from: reading,
          previous: state.snapshot,
          source: source.id,
          at: clock.now()
        )
        if let snapshot {
          update(.loaded(snapshot))
          updateQueue(reading.queue)
          guard snapshot.isPlaying else { return nil }
          let untilTrackEnds = snapshot.remaining(at: clock.now()).map { $0 + 1 } ?? .infinity
          return min(Self.resyncInterval, max(Self.minimumResyncInterval, untilTrackEnds))
        }
        if grantedIdleBrowser == nil {
          grantedIdleBrowser = browser
        }
      }
    }

    if sawTransientFailure {
      return handleTransientFailure()
    }
    consecutiveReadFailures = 0

    if let idleBrowser = grantedIdleBrowser {
      activeBrowser = idleBrowser
      update(.idle)
      return nil
    }
    if sawGrantedNoTab {
      update(.idle)
      return nil
    }
    if let browser = firstUndeterminedBrowser {
      activeBrowser = browser
      update(.needsAccess(isDenied: false))
      return nil
    }
    if let browser = firstDeniedBrowser {
      activeBrowser = browser
      update(.needsAccess(isDenied: true))
      return nil
    }
    if state.snapshot == nil {
      update(.idle)
    }
    return nil
  }

  /// A browser that could not be read (timeout, oversized or empty output) must not leave a stale
  /// "playing" state behind: retry with backoff, then fall back to idle and stop polling.
  private func handleTransientFailure() -> TimeInterval? {
    consecutiveReadFailures += 1
    guard consecutiveReadFailures < Self.maximumConsecutiveReadFailures else {
      consecutiveReadFailures = 0
      update(.idle)
      return nil
    }
    let backoff = Self.minimumResyncInterval * Double(1 << (consecutiveReadFailures - 1))
    return min(Self.resyncInterval, backoff)
  }

  // MARK: Browser Selection

  private func matchesPreference(_ browser: YouTubeMusicBrowser) -> Bool {
    guard let specific = browserPreference.specificBrowser else { return true }
    return browser == specific
  }

  private func isBrowserRunning(_ browser: YouTubeMusicBrowser) -> Bool {
    bridge.runningBrowsers().contains(browser)
  }

  private func runningCandidateBrowsers() -> [YouTubeMusicBrowser] {
    let running = bridge.runningBrowsers()
    if let specific = browserPreference.specificBrowser {
      return running.contains(specific) ? [specific] : []
    }
    return YouTubeMusicBrowser.allCases.filter { running.contains($0) }
  }

  private func orderedCandidates() -> [YouTubeMusicBrowser] {
    var candidates = runningCandidateBrowsers()
    if let activeBrowser, let index = candidates.firstIndex(of: activeBrowser), index > 0 {
      candidates.remove(at: index)
      candidates.insert(activeBrowser, at: 0)
    }
    return candidates
  }

  private func resolveInitialBrowser() -> YouTubeMusicBrowser? {
    runningCandidateBrowsers().first
  }

  private func targetBrowser() -> YouTubeMusicBrowser? {
    let candidates = runningCandidateBrowsers()
    if let activeBrowser, candidates.contains(activeBrowser) {
      return activeBrowser
    }
    return candidates.first
  }

  private func nextRunningBrowser(excluding browser: YouTubeMusicBrowser) -> YouTubeMusicBrowser? {
    runningCandidateBrowsers().first { $0 != browser }
  }

  private func update(_ newState: MediaProviderState) {
    if newState.snapshot == nil {
      updateQueue([])
    }
    guard newState != state else { return }
    state = newState
    onChange?(newState)
  }

  private func updateQueue(_ items: [YouTubeMusicQueueItem]) {
    let bounded = Array(items.prefix(MediaSession.maximumUpNextCount))
    queueDOMIndices = bounded.map(\.domIndex)
    let tracks = bounded.map(\.track)
    guard tracks != queue else { return }
    queue = tracks
    onQueueChange?(tracks)
  }
}
