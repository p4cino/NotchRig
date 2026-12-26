import Foundation

/// A subscription to changes. `cancel()` is synchronous and idempotent, and no callback runs after
/// it returns.
@MainActor
protocol AudioOutputObservation: AnyObject {
  func cancel()
}

/// The system's output devices: CoreAudio in the app, a fake in tests.
///
/// Listing, observing and switching the default output need no permission.
@MainActor
protocol AudioOutputProvider: AnyObject {
  func readState() -> AudioOutputState

  /// Makes the device with this UID the default output (and the system-sound output).
  /// Throws `AudioOutputError`.
  func setDefaultOutput(_ id: String) throws(AudioOutputError)

  /// Calls `onChange` (on the main actor) whenever the device list or the default output may have
  /// changed, whoever changed it. Never polls.
  func observe(_ onChange: @escaping @MainActor () -> Void) -> any AudioOutputObservation
}
