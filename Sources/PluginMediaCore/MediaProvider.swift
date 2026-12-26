import Foundation

public enum PlaybackCommand: Hashable, Sendable {
  case play
  case pause
  case next
  case previous
  case seek(to: TimeInterval)
}

/// What a provider currently knows about its player.
public enum MediaProviderState: Hashable, Sendable {
  case notRunning
  /// The player is running, but reading its state needs a permission the user has not granted.
  case needsAccess(isDenied: Bool)
  /// The player is running with nothing loaded.
  case idle
  case loaded(PlaybackSnapshot)

  public var snapshot: PlaybackSnapshot? {
    if case .loaded(let snapshot) = self { snapshot } else { nil }
  }
}

public enum MediaError: Error, Hashable, Sendable {
  case accessDenied
  case playerNotInstalled
  case playerNotRunning
  case launchFailed
  case commandFailed(String)
}

/// One controllable player. `MediaCoordinator` drives it; views never talk to it directly.
///
/// State arrives through a callback rather than an `AsyncStream`, because `stop()` has to take
/// effect before it returns and a stream may still deliver what it has buffered.
@MainActor
public protocol MediaProvider: AnyObject {
  var source: MediaSource { get }

  /// Reports the state now and after every change. Must not trigger a permission prompt.
  func start(onChange: @escaping @MainActor (MediaProviderState) -> Void)

  /// Releases observers and cancels work. `onChange` is not called once this returns.
  func stop()

  /// Re-reads the state if that is possible without a permission prompt.
  func refresh()

  /// Asks for the permission the provider needs. Call it only in response to a user action.
  func connect() async throws

  /// Opens the player.
  func launch() async throws

  /// Performs `command`. Call it only in response to a user action, since the first command may
  /// trigger a permission prompt.
  func send(_ command: PlaybackCommand) async throws

  /// Returns the cover of a track whose artwork is `.onDemand`, or `nil` if it has none.
  func loadArtwork(for track: MediaTrack) async throws -> Data?
}

extension MediaProvider {
  public func refresh() {}
  public func connect() async throws {}
  public func launch() async throws { throw MediaError.playerNotInstalled }
  public func loadArtwork(for track: MediaTrack) async throws -> Data? { nil }
}
