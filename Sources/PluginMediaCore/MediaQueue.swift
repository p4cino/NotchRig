/// A provider whose player exposes the list of tracks that play next, such as Spotify's queue.
///
/// Reading the queue is optional, often needs a sign-in and may use the network, so the provider
/// reads it only while `MediaCoordinator.setQueueVisible(_:for:)` says that someone is looking at
/// it. Any source can adopt this later without changes to the coordinator or the views.
@MainActor
public protocol MediaQueueProvider: MediaProvider {
  /// Reports the tracks that play next after every read. Like `start(onChange:)`, it never calls
  /// back once `stop()` has returned, and it must not trigger a permission prompt or a request
  /// on its own.
  func observeQueue(onChange: @escaping @MainActor ([MediaTrack]) -> Void)

  /// The "Playing Next" list of this source appeared on screen, or left it.
  func queueVisibilityDidChange(isVisible: Bool)

  /// Whether selecting a track in `upNext` skips playback to it.
  var canPlayQueuedTrack: Bool { get }

  /// Skips playback to `track` at `index` in the last reported queue.
  func playQueuedTrack(_ track: MediaTrack, at index: Int) async throws
}

extension MediaQueueProvider {
  public var canPlayQueuedTrack: Bool { false }

  public func playQueuedTrack(_ track: MediaTrack, at index: Int) async throws {
    throw MediaError.commandFailed(
      L10n.format("Queue selection is not supported by %@.", source.name))
  }
}

extension MediaSession {
  /// Most entries kept per source. The list under the player is a glance, not a browser.
  public static let maximumUpNextCount = 50
}
