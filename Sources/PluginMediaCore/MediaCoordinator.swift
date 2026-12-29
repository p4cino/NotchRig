import Foundation
import NotchPluginSDK
import Observation

#if os(macOS)
  import SwiftUI
#endif

extension PluginTabGroup {
  /// Shared tab group uniting built-in music plugins under one expanded notch tab.
  public static let music = PluginTabGroup(
    id: "dev.notchhub.group.music",
    name: "Music",
    shortName: "Music",
    systemImage: "music.note"
  )
}

/// What the interface shows about one attached player.
public struct MediaSession: Identifiable, Hashable, Sendable {
  public let source: MediaSource
  public internal(set) var state = MediaProviderState.notRunning
  /// Cover of the current track, once `MediaCoordinator.loadArtwork(for:)` has obtained it.
  public internal(set) var artwork: Data?
  /// Why the last action failed. The next successful action clears it.
  public internal(set) var error: MediaError?
  /// Tracks that play next, for a source that exposes its queue. Empty otherwise.
  public internal(set) var upNext: [MediaTrack] = []
  /// Whether selecting a track in `upNext` skips playback to it.
  public internal(set) var canSkipToQueuedTrack = false

  public var id: MediaSource.ID { source.id }
  public var snapshot: PlaybackSnapshot? { state.snapshot }
  public var isPlaying: Bool { snapshot?.isPlaying ?? false }
}

/// Joins the players of all enabled media plugins into one place.
///
/// Each plugin attaches its provider in `start` and detaches it in `stop`. Without attached
/// providers the coordinator holds nothing and does nothing. Everything it publishes or runs for a
/// source goes through the context of the plugin that owns the source, so the host's guarantees
/// about disabled plugins keep holding.
@Observable
@MainActor
public final class MediaCoordinator {
  /// How long a paused track stays in the compact notch.
  static let pausedActivityLifetime: TimeInterval = 5 * 60

  /// Attached players, sorted by name.
  public private(set) var sessions: [MediaSession] = []

  /// The source shown as a Live Activity: the one that most recently started playing, unless the
  /// user has selected another one since.
  public private(set) var activeSource: MediaSource.ID?

  @ObservationIgnored private var attachments: [MediaSource.ID: Attachment] = [:]
  /// Sources whose "Playing Next" list is on screen, also while their plugin is detached.
  @ObservationIgnored private var visibleQueues: Set<MediaSource.ID> = []
  @ObservationIgnored private var artworkCache = ArtworkCache()
  @ObservationIgnored private let clock: MediaClock
  @ObservationIgnored private let fetchArtwork: ArtworkFetcher

  /// Downloads the cover at a URL.
  public typealias ArtworkFetcher = @Sendable (URL) async throws -> Data

  public init(clock: MediaClock = .system, fetchArtwork: @escaping ArtworkFetcher) {
    self.clock = clock
    self.fetchArtwork = fetchArtwork
  }

  public func session(_ source: MediaSource.ID) -> MediaSession? {
    sessions.first { $0.id == source }
  }

  #if os(macOS)
    /// Registers a status view shown under the "Playing Next" list when `source` is displayed.
    /// Cleared automatically when `source` detaches.
    public func setStatusView(
      _ makeView: (@MainActor () -> AnyView?)?,
      for source: MediaSource.ID
    ) {
      attachments[source]?.statusView = makeView
    }

    /// Returns the status view registered for `source`, if any.
    public func statusView(for source: MediaSource.ID) -> AnyView? {
      attachments[source]?.statusView?()
    }
  #endif

  // MARK: Plugin lifecycle

  /// Starts `provider` on behalf of the plugin that owns `context`.
  public func attach(_ provider: any MediaProvider, context: PluginContext) {
    let source = provider.source
    detach(source.id)
    let attachment = Attachment(provider: provider, context: context)
    attachments[source.id] = attachment
    let canSkipToQueuedTrack = (provider as? any MediaQueueProvider)?.canPlayQueuedTrack ?? false
    sessions.append(MediaSession(source: source, canSkipToQueuedTrack: canSkipToQueuedTrack))
    sessions.sort { $0.source.name < $1.source.name }
    if activeSource == nil {
      activeSource = source.id
    }
    provider.start { [weak self, weak attachment] state in
      guard let self, let attachment, attachments[source.id] === attachment else { return }
      update(source.id, to: state)
    }
    (provider as? any MediaQueueProvider)?.observeQueue { [weak self, weak attachment] tracks in
      guard let self, let attachment, attachments[source.id] === attachment else { return }
      modify(source.id) { $0.upNext = Array(tracks.prefix(MediaSession.maximumUpNextCount)) }
    }
    if visibleQueues.contains(source.id) {
      (provider as? any MediaQueueProvider)?.queueVisibilityDidChange(isVisible: true)
    }
    refreshContributions()
  }

  /// Stops the provider and forgets everything about its source. Takes effect immediately.
  public func detach(_ source: MediaSource.ID) {
    guard let attachment = attachments.removeValue(forKey: source) else { return }
    attachment.cancelTasks()
    attachment.provider.stop()
    if attachment.activity != nil {
      attachment.context.endActivity(key: ActivityKey.nowPlaying)
    }
    attachment.context.setCommands([])
    sessions.removeAll { $0.id == source }
    artworkCache.removeAll(from: source)
    if activeSource == source {
      activeSource = bestSource
    }
    refreshContributions()
  }

  // MARK: User actions

  /// Makes `source` active until another one starts playing.
  public func select(_ source: MediaSource.ID) {
    guard attachments[source] != nil, activeSource != source else { return }
    activeSource = source
    refreshContributions()
  }

  public func send(_ command: PlaybackCommand, to source: MediaSource.ID) {
    perform(on: source) { try await $0.send(command) }
  }

  public func togglePlayback(of source: MediaSource.ID) {
    guard let session = session(source) else { return }
    send(session.isPlaying ? .pause : .play, to: source)
  }

  /// Asks for the permission the source needs to report its state.
  public func connect(_ source: MediaSource.ID) {
    perform(on: source) { try await $0.connect() }
  }

  /// Opens the player.
  public func launch(_ source: MediaSource.ID) {
    perform(on: source) { try await $0.launch() }
  }

  /// Re-reads the state when the user is about to look at it, and drops an error they may have
  /// resolved in the meantime. Never prompts.
  public func refresh(_ source: MediaSource.ID) {
    modify(source) { $0.error = nil }
    attachments[source]?.attemptedArtwork = nil
    attachments[source]?.provider.refresh()
    if source == activeSource {
      loadActiveArtworkIfNeeded()
    }
  }

  /// Skips playback to `track` at `index` in `source`'s current `upNext` list.
  /// Ignored for read-only queues, stale indices, detached sources, or mismatched track IDs.
  public func playQueuedTrack(_ track: MediaTrack, at index: Int, in source: MediaSource.ID) {
    guard let session = session(source),
      session.canSkipToQueuedTrack,
      index >= 0,
      index < session.upNext.count,
      session.upNext[index].id == track.id,
      let attachment = attachments[source],
      attachment.provider is any MediaQueueProvider
    else { return }
    perform(on: source) { [weak self, weak attachment] provider in
      guard let self, let attachment, self.attachments[source] === attachment,
        let queueProvider = provider as? any MediaQueueProvider,
        queueProvider.canPlayQueuedTrack
      else { return }
      try await queueProvider.playQueuedTrack(track, at: index)
    }
  }

  /// Tells a source that exposes its queue whether the "Playing Next" list is on screen. The
  /// source reads the queue only while it is.
  public func setQueueVisible(_ isVisible: Bool, for source: MediaSource.ID) {
    guard visibleQueues.contains(source) != isVisible else { return }
    if isVisible {
      visibleQueues.insert(source)
    } else {
      visibleQueues.remove(source)
    }
    (attachments[source]?.provider as? any MediaQueueProvider)?
      .queueVisibilityDidChange(isVisible: isVisible)
  }

  /// Runs actions of one source in order, so that a slow one cannot overtake the next.
  private func perform(
    on source: MediaSource.ID,
    _ action: @escaping @MainActor (any MediaProvider) async throws -> Void
  ) {
    guard let attachment = attachments[source] else { return }
    let previous = attachment.lastActionTask
    let actionID = UUID()
    let task = attachment.context.run { [weak self, weak attachment] in
      defer { attachment?.actionTasks[actionID] = nil }
      await previous?.value
      guard !Task.isCancelled, let provider = attachment?.provider else { return }
      var failure: MediaError?
      do {
        try await action(provider)
      } catch let error as MediaError {
        failure = error
      } catch {
        // Cancelled or refused by the context: the plugin is being disabled.
        return
      }
      guard !Task.isCancelled else { return }
      self?.modify(source) { $0.error = failure }
    }
    attachment.actionTasks[actionID] = task
    attachment.lastActionTask = task
  }

  // MARK: Artwork

  /// Obtains the cover of the source's current track and stores it in the session. Views call it
  /// when they appear, so nothing is loaded while nobody looks.
  public func loadArtwork(for source: MediaSource.ID) {
    guard let attachment = attachments[source], let session = session(source),
      session.artwork == nil, let snapshot = session.snapshot, let artwork = snapshot.artwork,
      let key = ArtworkKey(snapshot), attachment.pendingArtwork != key
    else { return }

    attachment.artworkTask?.cancel()
    attachment.pendingArtwork = key
    attachment.artworkTask = attachment.context.run { [weak self, weak attachment, fetchArtwork] in
      let data: Data? =
        switch artwork {
        case .data(let data): data
        case .url(let url): try? await fetchArtwork(url)
        case .onDemand: try? await attachment?.provider.loadArtwork(for: snapshot.track)
        }
      guard !Task.isCancelled, let self, let attachment, attachments[source] === attachment else {
        return
      }
      attachment.pendingArtwork = nil
      guard let data, !data.isEmpty, data.count <= ArtworkCache.maximumBytes else { return }
      artworkCache.insert(data, for: key)
      guard self.session(source)?.snapshot.flatMap(ArtworkKey.init) == key else { return }
      modify(source) { $0.artwork = data }
      refreshContributions()
    }
  }

  // MARK: State

  private func update(_ source: MediaSource.ID, to state: MediaProviderState) {
    guard let old = session(source), old.state != state else { return }
    let oldKey = old.snapshot.flatMap(ArtworkKey.init)
    let newKey = state.snapshot.flatMap(ArtworkKey.init)
    modify(source) {
      $0.state = state
      if newKey != oldKey {
        $0.artwork = newKey.flatMap { artworkCache.data(for: $0) }
      }
    }
    if newKey != oldKey {
      attachments[source]?.cancelArtwork()
    }

    let isPlaying = state.snapshot?.isPlaying ?? false
    if isPlaying && !old.isPlaying {
      activeSource = source
    } else if activeSource == source, old.snapshot != nil, state.snapshot == nil {
      activeSource = bestSource
    } else if old.snapshot == nil, state.snapshot != nil,
      activeSource.flatMap(session)?.snapshot == nil
    {
      activeSource = source
    }
    refreshContributions()
  }

  private func modify(_ source: MediaSource.ID, _ change: (inout MediaSession) -> Void) {
    guard let index = sessions.firstIndex(where: { $0.id == source }) else { return }
    var session = sessions[index]
    change(&session)
    if session != sessions[index] {
      sessions[index] = session
    }
  }

  /// The source to fall back to: a playing one, else one with a track, else any.
  private var bestSource: MediaSource.ID? {
    let best =
      sessions.first(where: \.isPlaying) ?? sessions.first { $0.snapshot != nil } ?? sessions.first
    return best?.id
  }

  // MARK: Live Activity and commands

  private func refreshContributions() {
    for session in sessions {
      guard let attachment = attachments[session.id] else { continue }
      let isActive = session.id == activeSource
      show(isActive ? session.liveActivity : nil, for: attachment)
      attachment.context.setCommands(
        session.commands(isActive: isActive, isOnlySource: sessions.count == 1, coordinator: self))
    }
    loadActiveArtworkIfNeeded()
  }

  private func loadActiveArtworkIfNeeded() {
    guard let source = activeSource, let attachment = attachments[source],
      let session = session(source), session.isPlaying, session.artwork == nil,
      let snapshot = session.snapshot, let key = ArtworkKey(snapshot),
      attachment.attemptedArtwork != key
    else { return }
    attachment.attemptedArtwork = key
    loadArtwork(for: source)
  }

  private func show(_ activity: LiveActivity?, for attachment: Attachment) {
    guard activity != attachment.activity else { return }
    attachment.activity = activity
    attachment.expiryTask?.cancel()
    attachment.expiryTask = nil
    let context = attachment.context
    guard let activity else {
      context.endActivity(key: ActivityKey.nowPlaying)
      return
    }
    context.publish(activity)
    guard activity.priority == .ambient else { return }
    // `attachment.activity` stays set, so an expired activity returns only when it changes.
    attachment.expiryTask = context.run { [weak context, weak attachment, clock] in
      do {
        try await clock.sleep(Self.pausedActivityLifetime)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      attachment?.expiryTask = nil
      context?.endActivity(key: ActivityKey.nowPlaying)
    }
  }
}

/// A provider together with the plugin context it runs in.
@MainActor
private final class Attachment {
  let provider: any MediaProvider
  let context: PluginContext
  /// Last activity handed to the host.
  var activity: LiveActivity?
  var actionTasks: [UUID: Task<Void, Never>] = [:]
  var lastActionTask: Task<Void, Never>?
  var artworkTask: Task<Void, Never>?
  var pendingArtwork: ArtworkKey?
  var attemptedArtwork: ArtworkKey?
  /// Removes a paused activity after a while.
  var expiryTask: Task<Void, Never>?
  #if os(macOS)
    /// Optional status view rendered below the queue list when this source is shown.
    var statusView: (@MainActor () -> AnyView?)?
  #endif

  init(provider: any MediaProvider, context: PluginContext) {
    self.provider = provider
    self.context = context
  }

  func cancelArtwork() {
    artworkTask?.cancel()
    artworkTask = nil
    pendingArtwork = nil
    attemptedArtwork = nil
  }

  func cancelTasks() {
    cancelArtwork()
    for task in actionTasks.values {
      task.cancel()
    }
    actionTasks.removeAll()
    lastActionTask = nil
    expiryTask?.cancel()
    expiryTask = nil
  }
}
