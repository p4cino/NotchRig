import Foundation
import NotchPluginSDK

/// Provides playback from a player that is controlled with AppleScript.
///
/// Notifications drive every update and need no permission. Scripts add what notifications lack,
/// such as artwork and the position after a seek, and run only once the user has granted access.
@MainActor
public final class ScriptedPlayerProvider: MediaProvider {
  /// Upper limit on how long a change the player does not announce, such as a seek made in its
  /// own window, can stay unnoticed while music is playing.
  static let resyncInterval: TimeInterval = 30
  static let minimumResyncInterval: TimeInterval = 5
  /// Players answer with their old state for about a second after a command.
  static let settlingTime: TimeInterval = 1.5

  public var source: MediaSource { player.source }

  private let player: any ScriptedPlayer
  private let bridge: any PlayerBridge
  private let context: PluginContext
  private let clock: MediaClock
  private var onChange: (@MainActor (MediaProviderState) -> Void)?
  private var state = MediaProviderState.notRunning
  /// The only repeating work. It ends unless music is playing and access is granted.
  private var resyncTask: Task<Void, Never>?

  public init(
    player: any ScriptedPlayer,
    bridge: any PlayerBridge,
    context: PluginContext,
    clock: MediaClock = .system
  ) {
    self.player = player
    self.bridge = bridge
    self.context = context
    self.clock = clock
  }

  // MARK: Lifecycle

  public func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    self.onChange = onChange
    bridge.startObserving { [weak self] in self?.handle($0) }
    state = bridge.isRunning ? .idle : .notRunning
    onChange(state)
    refresh()
  }

  public func stop() {
    onChange = nil
    bridge.stopObserving()
    resyncTask?.cancel()
    resyncTask = nil
  }

  // MARK: User actions

  public func connect() async throws {
    guard bridge.isRunning else { throw MediaError.playerNotRunning }
    try await requireAccess()
    refresh()
  }

  public func launch() async throws {
    try await bridge.launch()
  }

  public func send(_ command: PlaybackCommand) async throws {
    guard bridge.isRunning else { throw MediaError.playerNotRunning }
    try await requireAccess()
    try Task.checkCancellation()
    resyncTask?.cancel()
    predictEffect(of: command)
    do {
      _ = try await bridge.run(player.script(for: command))
    } catch {
      if !(error is CancellationError) {
        refresh()
      }
      throw error
    }
    scheduleResync(after: Self.settlingTime)
  }

  public func loadArtwork(for track: MediaTrack) async throws -> Data? {
    guard let script = player.artworkScript(for: track), bridge.isRunning,
      await bridge.automationAccess(askingUser: false) == .granted
    else { return nil }
    try Task.checkCancellation()
    return AppleScriptData.decode(try await bridge.run(script))
  }

  private func requireAccess() async throws {
    var result = AutomationAccess.undetermined
    let isGranted = try await context.requestAccess(to: .automation) { [bridge] in
      result = await bridge.automationAccess(askingUser: true)
      return result == .granted
    }
    guard isGranted else {
      if result == .denied, state.snapshot == nil, bridge.isRunning {
        update(.needsAccess(isDenied: true))
      }
      throw MediaError.accessDenied
    }
  }

  /// Shows the result at once, because players confirm a command only after about a second.
  private func predictEffect(of command: PlaybackCommand) {
    guard var snapshot = state.snapshot else { return }
    switch command {
    case .play: snapshot.setPlaying(true, at: clock.now())
    case .pause: snapshot.setPlaying(false, at: clock.now())
    case .seek(let elapsed): snapshot.seek(to: elapsed, at: clock.now())
    case .next, .previous: return
    }
    update(.loaded(snapshot))
  }

  // MARK: Events

  private func handle(_ event: PlayerEvent) {
    switch event {
    case .launched:
      if state == .notRunning {
        update(.idle)
      }
      scheduleResync(after: Self.settlingTime)
    case .terminated:
      resyncTask?.cancel()
      resyncTask = nil
      update(.notRunning)
    case .notification(let notification):
      // A player's last notification can arrive after it has quit.
      guard bridge.isRunning, let reading = player.reading(from: notification) else { return }
      apply(reading)
      refresh()
    }
  }

  private func apply(_ reading: PlayerReading) {
    let snapshot = PlaybackSnapshot(
      reading, previous: state.snapshot, source: source.id, at: clock.now())
    update(snapshot.map(MediaProviderState.loaded) ?? .idle)
  }

  private func update(_ newState: MediaProviderState) {
    guard newState != state else { return }
    state = newState
    onChange?(newState)
  }

  // MARK: Resynchronization

  public func refresh() {
    scheduleResync(after: 0)
  }

  private func scheduleResync(after delay: TimeInterval) {
    resyncTask?.cancel()
    guard onChange != nil, bridge.isRunning else { return }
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
        guard !Task.isCancelled, let next = await self?.resync() else { return }
        delay = next
      }
    }
  }

  /// Reads the state once. Returns the time until the next reading, or `nil` if none is needed.
  private func resync() async -> TimeInterval? {
    let access = await bridge.automationAccess(askingUser: false)
    guard !Task.isCancelled, bridge.isRunning else { return nil }
    guard access == .granted else {
      if state.snapshot == nil {
        update(.needsAccess(isDenied: access == .denied))
      }
      return nil
    }

    // A failed reading is not worth reporting: notifications still arrive, and the next
    // reading may succeed.
    let output = try? await bridge.run(player.stateScript)
    guard !Task.isCancelled, bridge.isRunning else { return nil }
    if let reading = output.flatMap(PlayerReading.init(scriptOutput:)) {
      apply(reading)
    } else if state.snapshot == nil {
      update(.idle)
    }

    guard let snapshot = state.snapshot, snapshot.isPlaying else { return nil }
    let untilTrackEnds = snapshot.remaining(at: clock.now()).map { $0 + 1 } ?? .infinity
    return min(Self.resyncInterval, max(Self.minimumResyncInterval, untilTrackEnds))
  }
}
