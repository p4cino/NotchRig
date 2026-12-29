import Foundation

public enum PlayerEvent: Hashable, Sendable {
  case launched
  case terminated
  case notification(PlayerNotification)
}

/// The user's decision about controlling one player through Apple Events.
public enum AutomationAccess: Hashable, Sendable {
  case granted
  case denied
  case undetermined
}

/// Everything a scripted player needs from macOS. Tests replace it.
@MainActor
public protocol PlayerBridge: AnyObject {
  var isRunning: Bool { get }

  func launch() async throws

  /// Delivers events until `stopObserving()`. Needs no permission.
  func startObserving(_ onEvent: @escaping @MainActor (PlayerEvent) -> Void)

  /// `onEvent` is not called once this returns.
  func stopObserving()

  /// With `askingUser`, shows the system prompt if the user has not decided yet.
  func automationAccess(askingUser: Bool) async -> AutomationAccess

  /// Runs `script` and returns its result. Cancelling the task terminates the script.
  func run(_ script: PlayerScript) async throws -> String
}

/// Describes a player that is controlled with AppleScript and announces changes through
/// distributed notifications. Pure translation: it performs no I/O.
public protocol ScriptedPlayer: Sendable {
  var source: MediaSource { get }

  /// Its result must be readable by `PlayerReading.init(scriptOutput:)`.
  var stateScript: PlayerScript { get }

  func script(for command: PlaybackCommand) -> PlayerScript

  /// Returns the cover as AppleScript data, or `nil` if the player cannot export it.
  func artworkScript(for track: MediaTrack) -> PlayerScript?

  /// Returns the upcoming queue script, or `nil` if the player exposes no queue.
  var queueScript: PlayerScript? { get }

  /// Whether selecting a queued track can skip playback to it.
  var canPlayQueuedTrack: Bool { get }

  /// Parses output from `queueScript` into upcoming tracks.
  func parseQueue(_ output: String) -> [MediaTrack]

  /// Returns a script that skips playback to `track`, or `nil` if unsupported or invalid.
  func playQueuedTrackScript(for track: MediaTrack) -> PlayerScript?

  /// Returns `nil` for a payload that says nothing about playback.
  func reading(from notification: PlayerNotification) -> PlayerReading?
}

extension ScriptedPlayer {
  public func artworkScript(for track: MediaTrack) -> PlayerScript? { nil }
  public var queueScript: PlayerScript? { nil }
  public var canPlayQueuedTrack: Bool { false }
  public func parseQueue(_ output: String) -> [MediaTrack] { [] }
  public func playQueuedTrackScript(for track: MediaTrack) -> PlayerScript? { nil }
}
