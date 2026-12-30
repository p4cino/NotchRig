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
  /// The tap's format could not be read; the payload is the `OSStatus`.
  case formatUnavailable(Int32)
  case createAggregateFailed(Int32)
  case startFailed(Int32)
}

struct TapFormat: Hashable, Sendable {
  var sampleRate: Double
  var channelCount: Int
}

/// Where the system's private aggregate device of this plugin is named. `PluginAudioOutput` hides
/// every device whose UID starts with this prefix from its list. Keep the two in step.
enum ProcessTapNaming {
  static let aggregateUIDPrefix = "dev.notchrig.waveform."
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

/// Runs the steps of a process tap in a fixed order and undoes them in the reverse order.
///
/// Teardown is always `stopIO` → `destroyAggregateDevice` → `destroyTap`, on every path: `stop()`,
/// a failed `start()` and `deinit`. A session is single-use and is not `Sendable`: whoever creates
/// it owns it, on one thread at a time.
final class ProcessTapSession {
  private enum State {
    case idle
    case running
    case finished
  }

  let ring: SampleRing
  private let backend: any ProcessTapBackend
  private var state = State.idle

  init(backend: any ProcessTapBackend, ring: SampleRing) {
    self.backend = backend
    self.ring = ring
  }

  deinit {
    stop()
  }

  var isRunning: Bool { state == .running }

  /// Creates the tap, checks its format, creates the aggregate device and starts the IO proc.
  /// A failure at any step rolls back the steps already attempted, and the session is finished.
  func start() throws(ProcessTapError) {
    guard state == .idle else { return }
    var hasTap = false
    var hasAggregate = false
    var hasIO = false
    do {
      try backend.createTap()
      hasTap = true
      _ = try backend.readFormat()
      try backend.createAggregateDevice()
      hasAggregate = true
      // The IO proc may exist even when starting the device failed, so it is rolled back too.
      hasIO = true
      try backend.startIO(into: ring)
      state = .running
    } catch {
      state = .finished
      if hasIO { backend.stopIO() }
      if hasAggregate { backend.destroyAggregateDevice() }
      if hasTap { backend.destroyTap() }
      throw error
    }
  }

  /// Synchronous and idempotent.
  func stop() {
    let wasRunning = state == .running
    state = .finished
    guard wasRunning else { return }
    backend.stopIO()
    backend.destroyAggregateDevice()
    backend.destroyTap()
  }
}

/// Builds a throwaway session to make macOS show the System Audio Recording prompt, then tears it
/// down at once.
enum ProcessTapProbe {
  /// True when the whole pipeline could be created. It says nothing about the user's answer.
  static func run(backend: any ProcessTapBackend) -> Bool {
    let session = ProcessTapSession(backend: backend, ring: SampleRing())
    defer { session.stop() }
    do {
      try session.start()
      return true
    } catch {
      return false
    }
  }
}

/// Everything the waveform needs from the system.
struct WaveformServices {
  /// Makes the backend of one session. May be called off the main actor, by the probe.
  var makeBackend: @Sendable () -> any ProcessTapBackend
  var access: any AudioCaptureAccess
  var routes: any OutputRouteObserver
  /// Opens a URL, as for System Settings.
  var open: @MainActor @Sendable (URL) -> Void
  /// Identifies this build of the app. macOS ties the System Audio Recording grant to the code
  /// identity, and an ad-hoc signed build gets a new one every time it changes, so a saved
  /// "connected" choice from another build must not start a capture (and its prompt) by itself.
  var buildIdentity: String
}
