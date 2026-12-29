import Foundation
import NotchPluginSDK
import Observation
import PluginMediaCore

/// Coordinates LRCLIB lookups, caching, event-driven lyric sync, commands, and overlays.
///
/// Uses zero polling: while playing synchronized lyrics, at most one `context.run` sleep task waits
/// until the next reachable line timestamp (adjusted for `playbackRate`). When paused, idle,
/// stopped, or showing non-synced lyrics, no timer task exists.
@Observable
@MainActor
final class LyricsModel {
  enum LoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded(LyricsContent)
    case failed(String)
  }

  static let preferencesKey = "preferences"
  static let liveActivityCharacterLimit = 48

  enum ActivityKey {
    static let liveLyric = "lyrics.live"
  }

  enum CommandKey {
    static let popOut = "lyrics.popout"
    static let strip = "lyrics.strip"
    static let refresh = "lyrics.refresh"
  }

  private(set) var activeSource: MediaSource.ID?
  private(set) var snapshot: PlaybackSnapshot?
  private(set) var activeQuery: LyricsTrackQuery?
  private(set) var loadState: LoadState = .idle
  private(set) var activeLineIndex: Int?
  private(set) var isPopOutOpen = false
  private(set) var cacheNotice: String?

  var preferences: LyricsPreferences {
    didSet {
      guard preferences != oldValue else { return }
      savePreferences()
      publishLiveActivity()
      windowHooks?.updateStrip()
      refreshCommands()
    }
  }

  @ObservationIgnored private let media: MediaCoordinator
  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let client: LRCLIBClient
  @ObservationIgnored private let cache: LyricsCache
  @ObservationIgnored private let clock: MediaClock
  @ObservationIgnored private let hostGlass: @MainActor () -> LyricsHostGlass
  @ObservationIgnored private var windowHooks: (any LyricsWindowHooks)?
  @ObservationIgnored private var observation: MediaObservation?
  @ObservationIgnored private var fetchTask: Task<Void, Never>?
  @ObservationIgnored private var syncTask: Task<Void, Never>?
  @ObservationIgnored private var fetchGeneration = 0
  @ObservationIgnored private var isStopped = false

  init(
    media: MediaCoordinator,
    context: PluginContext,
    client: LRCLIBClient,
    cache: LyricsCache,
    clock: MediaClock,
    windowHooks: (any LyricsWindowHooks)? = nil,
    hostGlass: @escaping @MainActor () -> LyricsHostGlass = { LyricsHostGlass() }
  ) {
    self.media = media
    self.context = context
    self.client = client
    self.cache = cache
    self.clock = clock
    self.windowHooks = windowHooks
    self.hostGlass = hostGlass
    preferences = context.preference(forKey: Self.preferencesKey) ?? LyricsPreferences()
    refreshCommands()
    observation = MediaObservation(media: media) { [weak self] playback in
      self?.handlePlaybackChange(playback)
    }
  }

  /// Read while a view is drawn, so a change of the host's setting redraws the overlays.
  var glass: LyricsHostGlass { hostGlass() }

  var syncedLyrics: SyncedLyrics? {
    guard case .loaded(.synced(let synced)) = loadState else { return nil }
    return synced
  }

  /// Currently active non-empty lyric line, or `nil` before the first line or during breaks.
  var activeLine: LyricLine? {
    guard let synced = syncedLyrics,
      let index = activeLineIndex,
      synced.lines.indices.contains(index)
    else { return nil }
    let line = synced.lines[index]
    return line.text.isEmpty ? nil : line
  }

  var shouldShowCompactStrip: Bool {
    !isStopped && preferences.showsLiveStrip && snapshot?.isPlaying == true && activeLine != nil
  }

  func attachWindowHooks(_ hooks: any LyricsWindowHooks) {
    guard !isStopped else { return }
    windowHooks = hooks
    hooks.updateStrip()
  }

  /// Synchronously stops observation, cancels all tasks, clears Live Activity, and closes windows.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    observation?.stop()
    observation = nil
    cancelTasks()
    isPopOutOpen = false
    context.endActivity(key: ActivityKey.liveLyric)
    windowHooks?.closeAll()
    windowHooks = nil
  }

  // MARK: Actions

  /// Seeks the active player to `line.timestamp` and updates the local highlight immediately.
  func seek(to line: LyricLine) {
    guard !isStopped,
      let source = activeSource,
      var updated = snapshot,
      line.timestamp.isFinite,
      line.timestamp >= 0
    else { return }
    let clamped = min(line.timestamp, updated.track.duration ?? .infinity)
    media.send(.seek(to: clamped), to: source)
    updated.seek(to: clamped, at: clock.now())
    snapshot = updated
    resyncTimeline()
  }

  /// Re-fetches lyrics for the active track from LRCLIB, bypassing cache.
  func refresh() {
    guard !isStopped, let query = activeQuery else { return }
    cacheNotice = nil
    startFetch(for: query, forceRefresh: true)
  }

  func clearCache() {
    guard !isStopped else { return }
    let cache = cache
    context.run { [weak self] in
      await cache.clear()
      guard !Task.isCancelled, let self, !self.isStopped else { return }
      self.cacheNotice = L10n.string("Lyrics cache cleared.")
    }
  }

  func togglePopOut() {
    guard !isStopped else { return }
    isPopOutOpen.toggle()
    windowHooks?.setPopOutVisible(isPopOutOpen)
    refreshCommands()
  }

  func handlePopOutClosed() {
    guard isPopOutOpen else { return }
    isPopOutOpen = false
    refreshCommands()
  }

  func toggleLiveStrip() {
    guard !isStopped else { return }
    preferences.showsLiveStrip.toggle()
  }

  // MARK: Playback Observation

  private func handlePlaybackChange(_ playback: ObservedPlayback?) {
    guard !isStopped else { return }
    guard let playback else {
      activeSource = nil
      snapshot = nil
      activeQuery = nil
      loadState = .idle
      activeLineIndex = nil
      cacheNotice = nil
      cancelTasks()
      publishLiveActivity()
      windowHooks?.updateStrip()
      refreshCommands()
      return
    }

    let previousQuery = activeQuery
    let nextQuery = LyricsTrackQuery(track: playback.snapshot.track)
    activeSource = playback.source
    snapshot = playback.snapshot
    activeQuery = nextQuery

    if nextQuery != previousQuery {
      activeLineIndex = nil
      cacheNotice = nil
      syncTask?.cancel()
      syncTask = nil
      publishLiveActivity()
      windowHooks?.updateStrip()
      refreshCommands()
      if let nextQuery {
        startFetch(for: nextQuery, forceRefresh: false)
      } else {
        fetchGeneration += 1
        fetchTask?.cancel()
        fetchTask = nil
        loadState = .loaded(.notFound)
      }
    } else {
      resyncTimeline()
    }
  }

  // MARK: Fetching

  private func startFetch(for query: LyricsTrackQuery, forceRefresh: Bool) {
    fetchGeneration += 1
    let generation = fetchGeneration
    fetchTask?.cancel()
    syncTask?.cancel()
    syncTask = nil
    activeLineIndex = nil
    loadState = .loading
    publishLiveActivity()
    windowHooks?.updateStrip()

    let client = client
    let cache = cache
    fetchTask = context.run { [weak self] in
      if !forceRefresh, let cached = await cache.load(for: query) {
        guard !Task.isCancelled, let self, self.isCurrentFetch(generation, query: query) else {
          return
        }
        self.applyLoaded(cached)
        return
      }
      guard !Task.isCancelled else { return }
      do {
        let fetched = try await client.fetchLyrics(for: query)
        guard !Task.isCancelled, let self, self.isCurrentFetch(generation, query: query) else {
          return
        }
        await cache.store(fetched, for: query)
        guard !Task.isCancelled, self.isCurrentFetch(generation, query: query) else { return }
        self.applyLoaded(fetched)
      } catch is CancellationError {
        return
      } catch let error as LRCLIBError {
        guard !Task.isCancelled, let self, self.isCurrentFetch(generation, query: query) else {
          return
        }
        self.applyFailure(error.userMessage)
      } catch {
        guard !Task.isCancelled, let self, self.isCurrentFetch(generation, query: query) else {
          return
        }
        self.applyFailure(LRCLIBError.networkFailed.userMessage)
      }
    }
  }

  private func isCurrentFetch(_ generation: Int, query: LyricsTrackQuery) -> Bool {
    !isStopped && fetchGeneration == generation && activeQuery == query
  }

  private func applyLoaded(_ content: LyricsContent) {
    fetchTask = nil
    loadState = .loaded(content)
    resyncTimeline()
  }

  private func applyFailure(_ message: String) {
    fetchTask = nil
    loadState = .failed(message)
    activeLineIndex = nil
    publishLiveActivity()
    windowHooks?.updateStrip()
  }

  // MARK: Event-driven Synchronization

  private func resyncTimeline() {
    syncTask?.cancel()
    syncTask = nil

    guard !isStopped, let synced = syncedLyrics, let snapshot else {
      activeLineIndex = nil
      publishLiveActivity()
      windowHooks?.updateStrip()
      return
    }

    let schedule = LyricsSchedule.evaluate(lyrics: synced, snapshot: snapshot, at: clock.now())
    if activeLineIndex != schedule.activeIndex {
      activeLineIndex = schedule.activeIndex
    }
    publishLiveActivity()
    windowHooks?.updateStrip()

    guard let delay = schedule.delayUntilNext else { return }
    syncTask = context.run { [weak self, clock] in
      do {
        try await clock.sleep(delay)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, !self.isStopped else { return }
      self.syncTask = nil
      self.resyncTimeline()
    }
  }

  // MARK: Live Activity, Commands & Preferences

  private func publishLiveActivity() {
    guard !isStopped,
      preferences.showsLiveActivity,
      snapshot?.isPlaying == true,
      let line = activeLine,
      let trackTitle = snapshot?.track.title.sanitizedLyricText
    else {
      context.endActivity(key: ActivityKey.liveLyric)
      return
    }
    let activity = LiveActivity(
      key: ActivityKey.liveLyric,
      title: trackTitle.isEmpty ? L10n.string("Lyrics") : trackTitle,
      systemImage: "quote.bubble",
      content: .text(line.text.truncatedLyric(to: Self.liveActivityCharacterLimit)),
      priority: .ambient,
      relevantContexts: [.media]
    )
    context.publish(activity)
  }

  private func refreshCommands() {
    guard !isStopped else { return }
    var commands = [
      command(
        CommandKey.popOut,
        isPopOutOpen ? L10n.string("Hide Lyrics Window") : L10n.string("Show Lyrics Window"),
        ["lyrics", "window", "popout", "lrc"],
        "rectangle.portrait.and.arrow.right"
      ) { $0.togglePopOut() },
      command(
        CommandKey.strip,
        preferences.showsLiveStrip
          ? L10n.string("Hide Live Lyrics Strip") : L10n.string("Show Live Lyrics Strip"),
        ["lyrics", "strip", "notch", "overlay"],
        "text.quote"
      ) { $0.toggleLiveStrip() },
    ]
    if activeQuery != nil {
      commands.append(
        command(
          CommandKey.refresh,
          L10n.string("Refresh Lyrics"),
          ["lyrics", "reload", "lrclib"],
          "arrow.clockwise"
        ) { $0.refresh() })
    }
    context.setCommands(commands)
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (LyricsModel) -> Void
  ) -> PluginCommand {
    PluginCommand(key: key, title: title, keywords: keywords, systemImage: systemImage) {
      [weak self] in
      self.map(action)
    }
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view may outlive the plugin by one update; ignore its trailing write.
    } catch {
      assertionFailure("LyricsPreferences must always be encodable: \(error)")
    }
  }

  private func cancelTasks() {
    fetchGeneration += 1
    fetchTask?.cancel()
    fetchTask = nil
    syncTask?.cancel()
    syncTask = nil
  }
}
