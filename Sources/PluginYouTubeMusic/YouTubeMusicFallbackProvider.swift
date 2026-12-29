import Foundation
import PluginMediaCore

/// Composes the direct YouTube Music browser provider with an optional MediaRemote adapter
/// fallback under a single `MediaSource.ID` and `PluginContext`.
///
/// Attaching one composite provider avoids overwriting commands or prematurely ending the plugin's
/// Live Activity in `MediaCoordinator`.
@MainActor
public final class YouTubeMusicFallbackProvider: MediaQueueProvider {
  private enum Owner {
    case primary
    case fallback
  }

  public var source: MediaSource { primary.source }
  public var canPlayQueuedTrack: Bool {
    (primary as? any MediaQueueProvider)?.canPlayQueuedTrack ?? false
  }

  private let primary: any MediaProvider
  private let fallback: any MediaProvider
  private var isFallbackEnabled: Bool
  private var isStarted = false
  private var isFallbackStarted = false
  private var onChange: (@MainActor (MediaProviderState) -> Void)?
  private var onQueueChange: (@MainActor ([MediaTrack]) -> Void)?
  private var primaryQueue: [MediaTrack] = []
  private var lastEmittedQueue: [MediaTrack]?
  private var primaryState = MediaProviderState.notRunning
  private var fallbackState = MediaProviderState.notRunning
  private var lastEmittedState: MediaProviderState?
  private var onFallbackSuspendedChange: (@MainActor (Bool) -> Void)?

  public init(
    primary: any MediaProvider,
    fallback: any MediaProvider,
    isFallbackEnabled: Bool = false,
    onFallbackSuspendedChange: (@MainActor (Bool) -> Void)? = nil
  ) {
    self.primary = primary
    self.fallback = fallback
    self.isFallbackEnabled = isFallbackEnabled
    self.onFallbackSuspendedChange = onFallbackSuspendedChange
  }

  public func setFallbackEnabled(_ enabled: Bool) {
    guard isFallbackEnabled != enabled else { return }
    isFallbackEnabled = enabled
    reconcileFallbackLifecycle()
    emitEffectiveState()
    emitEffectiveQueue()
  }

  public func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    stop()
    self.onChange = onChange
    isStarted = true
    primary.start { [weak self] state in
      guard let self, self.isStarted else { return }
      self.primaryState = state
      self.reconcileFallbackLifecycle()
      self.emitEffectiveState()
      self.emitEffectiveQueue()
    }
    reconcileFallbackLifecycle()
    emitEffectiveState()
    emitEffectiveQueue()
  }

  public func stop() {
    isStarted = false
    onChange = nil
    onQueueChange = nil
    primaryQueue = []
    lastEmittedQueue = nil
    lastEmittedState = nil
    stopFallbackIfRunning()
    primary.stop()
    primaryState = .notRunning
    fallbackState = .notRunning
  }

  public func observeQueue(onChange: @escaping @MainActor ([MediaTrack]) -> Void) {
    self.onQueueChange = onChange
    (primary as? any MediaQueueProvider)?.observeQueue { [weak self] tracks in
      guard let self, self.isStarted else { return }
      self.primaryQueue = tracks
      self.emitEffectiveQueue()
    }
    emitEffectiveQueue()
  }

  public func queueVisibilityDidChange(isVisible: Bool) {
    (primary as? any MediaQueueProvider)?.queueVisibilityDidChange(isVisible: isVisible)
  }

  public func playQueuedTrack(_ track: MediaTrack, at index: Int) async throws {
    guard activeOwner == .primary,
      let queueProvider = primary as? any MediaQueueProvider,
      queueProvider.canPlayQueuedTrack
    else {
      throw MediaError.commandFailed(
        L10n.string("Queue selection is unavailable during fallback playback."))
    }
    try await queueProvider.playQueuedTrack(track, at: index)
  }

  public func refresh() {
    primary.refresh()
    if isFallbackStarted {
      fallback.refresh()
    }
  }

  public func connect() async throws {
    try await primary.connect()
  }

  public func launch() async throws {
    try await primary.launch()
  }

  public func send(_ command: PlaybackCommand) async throws {
    switch activeOwner {
    case .primary:
      try await primary.send(command)
    case .fallback:
      try await fallback.send(command)
    }
  }

  public func loadArtwork(for track: MediaTrack) async throws -> Data? {
    switch activeOwner {
    case .primary:
      return try await primary.loadArtwork(for: track)
    case .fallback:
      return try await fallback.loadArtwork(for: track)
    }
  }

  // MARK: Precedence & fallback lifecycle

  private var primaryIsPlaying: Bool {
    primaryState.snapshot?.isPlaying ?? false
  }

  private var activeOwner: Owner {
    guard isFallbackEnabled, !primaryIsPlaying else { return .primary }
    if fallbackState.snapshot?.isPlaying == true {
      return .fallback
    }
    if primaryState.snapshot == nil, fallbackState.snapshot != nil {
      return .fallback
    }
    return .primary
  }

  private func reconcileFallbackLifecycle() {
    guard isStarted, isFallbackEnabled else {
      stopFallbackIfRunning()
      onFallbackSuspendedChange?(false)
      return
    }
    if primaryIsPlaying {
      stopFallbackIfRunning()
      onFallbackSuspendedChange?(true)
      return
    }
    onFallbackSuspendedChange?(false)
    guard !isFallbackStarted else { return }
    isFallbackStarted = true
    fallback.start { [weak self] state in
      guard let self, self.isStarted, self.isFallbackStarted else { return }
      self.fallbackState = state
      self.emitEffectiveState()
      self.emitEffectiveQueue()
    }
  }

  private func stopFallbackIfRunning() {
    guard isFallbackStarted else { return }
    isFallbackStarted = false
    fallback.stop()
    fallbackState = .notRunning
  }

  private func emitEffectiveState() {
    guard isStarted else { return }
    let next = computeEffectiveState()
    guard next != lastEmittedState else { return }
    lastEmittedState = next
    onChange?(next)
  }

  private func emitEffectiveQueue() {
    guard isStarted, let onQueueChange else { return }
    let next: [MediaTrack] = activeOwner == .primary ? primaryQueue : []
    guard next != lastEmittedQueue else { return }
    lastEmittedQueue = next
    onQueueChange(next)
  }

  private func computeEffectiveState() -> MediaProviderState {
    switch activeOwner {
    case .primary:
      return primaryState
    case .fallback:
      guard case .loaded(let snapshot) = fallbackState else { return primaryState }
      return .loaded(rewritten(snapshot))
    }
  }

  /// Rewrites fallback snapshots to `primary.source.id` so `MediaCoordinator`'s `ArtworkCache`
  /// tracks and evicts covers under the single attached source.
  private func rewritten(_ snapshot: PlaybackSnapshot) -> PlaybackSnapshot {
    guard snapshot.source != primary.source.id else { return snapshot }
    return PlaybackSnapshot(
      source: primary.source.id,
      track: snapshot.track,
      artwork: snapshot.artwork,
      isPlaying: snapshot.isPlaying,
      playbackRate: snapshot.playbackRate,
      elapsed: snapshot.elapsedAtReferenceDate,
      at: snapshot.referenceDate
    )
  }
}
