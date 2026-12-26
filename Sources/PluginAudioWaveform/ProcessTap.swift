import Foundation

// The seams of the Core Audio Process Tap pattern. Everything here is plain Swift that compiles on
// Linux; the CoreAudio calls live in macOS/CoreAudioProcessTap.swift. Issue #46 (per-app audio and
// equalizer) lifts ProcessTap.swift, SampleRing.swift and macOS/CoreAudioProcessTap.swift as they are.

enum ProcessTapError: Error, Hashable, Sendable {
  case noOutputDevice
  /// `AudioHardwareCreateProcessTap` failed; the payload is its `OSStatus`.
  case createTapFailed(Int32)
  /// The tap delivers something other than 32-bit float linear PCM.
  case unsupportedFormat
  case createAggregateFailed(Int32)
  case startFailed(Int32)
}

struct TapFormat: Hashable, Sendable {
  var sampleRate: Double
  var channelCount: Int
}

/// One Core Audio call per method, so that a fake can record the order. A backend serves exactly one
/// session. Every `destroy…` and `stop…` method is a no-op when its resource does not exist.
protocol ProcessTapBackend: AnyObject {
  func createTap() throws(ProcessTapError)
  /// Throws `.unsupportedFormat` unless the tap delivers Float32.
  func readFormat() throws(ProcessTapError) -> TapFormat
  func createAggregateDevice() throws(ProcessTapError)
  /// Registers the IO proc, which appends a mono mix to `ring`, and starts the device.
  func startIO(into ring: SampleRing) throws(ProcessTapError)
  func stopIO()
  func destroyAggregateDevice()
  func destroyTap()
}

/// A subscription that can be cancelled. `cancel()` is synchronous and idempotent, and no callback
/// runs after it returns.
@MainActor
protocol CaptureObservation: AnyObject {
  func cancel()
}

/// Reports that the default output device changed, so a running tap can follow it.
@MainActor
protocol OutputRouteObserver: AnyObject {
  func observe(_ onChange: @escaping @MainActor () -> Void) -> any CaptureObservation
}

/// Triggers the System Audio Recording prompt. Called only after the user pressed Connect.
protocol AudioCaptureAccess: Sendable {
  /// Returns `true` when the capture pipeline could be created. It says nothing about the user's
  /// answer: macOS offers no public way to read it, and a refused tap delivers silence.
  func promptForAccess() async -> Bool
}

/// Fixed-size single-producer single-consumer buffer of mono samples.
/// SCAFFOLD: replaced by the real atomic ring buffer.
final class SampleRing: Sendable {
  init() {}
}
