import Foundation

/// Mute state of the system's default input device.
enum MicrophoneState: Hashable, Sendable {
  /// No input device, or one that cannot be muted.
  case unavailable
  case live
  case muted
}

enum MicrophoneError: Error, Hashable, Sendable {
  case unavailable
  /// The device has neither a mute switch nor a volume control we may change.
  case notSettable
  /// CoreAudio refused; the payload is its `OSStatus`.
  case failed(Int32)
}

/// A subscription to changes. `cancel()` is synchronous and idempotent, and no callback runs after
/// it returns.
@MainActor
protocol MicrophoneObservation: AnyObject {
  func cancel()
}

/// The system's default input device: CoreAudio in the app, a mock in tests.
///
/// Reading and changing mute never prompts for the Microphone permission, because nothing is
/// recorded.
@MainActor
protocol MicrophoneControl: AnyObject {
  var state: MicrophoneState { get }

  /// Mutes or unmutes the default input device. Throws `MicrophoneError`.
  func setMuted(_ isMuted: Bool) throws

  /// Calls `onChange` (on the main actor) whenever `state` may have changed: the default device
  /// switched, or its mute or volume was changed by anyone.
  func observe(_ onChange: @escaping @MainActor () -> Void) -> any MicrophoneObservation
}
