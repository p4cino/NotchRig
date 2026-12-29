import Foundation

/// A cancellable event subscription. `cancel()` is synchronous and idempotent, and no callback runs
/// after it returns.
@MainActor
protocol EqualizerObservation: AnyObject {
  func cancel()
}

/// Observes whether a voice/video call is using the default input device.
///
/// The macOS implementation watches Core Audio `kAudioDevicePropertyDeviceIsRunningSomewhere`
/// (and input stream activity on duplex devices), which requires **no microphone permission**.
@MainActor
protocol CallActivityDetector: AnyObject {
  var isCallActive: Bool { get }
  func observe(_ onChange: @escaping @MainActor (Bool) -> Void) -> any EqualizerObservation
}

/// Observes changes to the default output device so the EQ tap can rebuild cleanly.
@MainActor
protocol EqualizerRouteObserver: AnyObject {
  func observe(_ onChange: @escaping @MainActor () -> Void) -> any EqualizerObservation
}

/// Observes whether anything is playing on the default output device.
///
/// Without this the tap, its private aggregate device and its IO proc stay running after the user
/// connects and enables the EQ, even when the Mac is idle, locked or silent: an aggregate device
/// wakes the CPU every buffer period. It reports the output device's
/// `kAudioDevicePropertyDeviceIsRunningSomewhere`, which covers browser, game and player audio.
@MainActor
protocol EqualizerOutputActivityObserver: AnyObject {
  func observe(_ onChange: @escaping @MainActor (Bool) -> Void) -> any EqualizerObservation
}

/// Observes process object IDs currently tapped and re-routed by `PluginPerAppAudio` inside the
/// same app process so the global EQ tap excludes them and prevents doubled audio.
@MainActor
protocol EqualizerExcludedProcessObserver: AnyObject {
  func observe(_ onChange: @escaping @MainActor (Set<UInt32>) -> Void) -> any EqualizerObservation
}

/// Triggers the System Audio Recording prompt. Called only after the user presses Connect.
protocol EqualizerCaptureAccess: Sendable {
  /// Returns `true` when the probe pipeline could be created. macOS offers no public API to read
  /// whether the user allowed or denied recording.
  func promptForAccess() async -> Bool
}

/// One Core Audio call per method for the global EQ tap session.
protocol EqualizerTapBackend: AnyObject {
  /// Creates a global stereo tap excluding Notch Hub's own process (plus any processes currently
  /// re-routed by `PluginPerAppAudio`) to prevent feedback loops and doubled audio.
  func createGlobalTapExcludingSelf(additionalExcludedProcessObjectIDs: [UInt32])
    throws(EqualizerError)
  func readFormat() throws(EqualizerError) -> EqualizerTapFormat
  func createAggregateDevice() throws(EqualizerError)
  func startIO(dsp: EqualizerDSPState) throws(EqualizerError)
  func stopIO()
  func destroyAggregateDevice()
  func destroyTap()
}

/// Single-use session enforcing teardown order `stopIO` → `destroyAggregateDevice` → `destroyTap`
/// on `stop()`, failed `start()`, and `deinit`.
final class EqualizerTapSession {
  private enum State {
    case idle
    case running
    case finished
  }

  let dsp: EqualizerDSPState
  private let backend: any EqualizerTapBackend
  private var state = State.idle
  private(set) var negotiatedSampleRate = EqualizerDSP.defaultSampleRate
  private(set) var excludedProcessObjectIDs: Set<UInt32> = []

  init(backend: any EqualizerTapBackend, dsp: EqualizerDSPState) {
    self.backend = backend
    self.dsp = dsp
  }

  deinit {
    stop()
  }

  var isRunning: Bool { state == .running }

  /// Creates the tap, reads the real tap format, updates DSP coefficients for that exact sample
  /// rate, creates the aggregate device, and starts IO. Any failure rolls back in reverse order.
  func start(gains: [Double], excludedProcessObjectIDs: Set<UInt32> = []) throws(EqualizerError) {
    guard state == .idle else { return }
    self.excludedProcessObjectIDs = excludedProcessObjectIDs
    var hasTap = false
    var hasAggregate = false
    var hasIO = false
    do {
      try backend.createGlobalTapExcludingSelf(
        additionalExcludedProcessObjectIDs: excludedProcessObjectIDs.sorted())
      hasTap = true
      let format = try backend.readFormat()
      negotiatedSampleRate = format.sampleRate
      dsp.resetDelays()
      dsp.configure(gains: gains, sampleRate: format.sampleRate, isBypassed: false)
      try backend.createAggregateDevice()
      hasAggregate = true
      hasIO = true
      try backend.startIO(dsp: dsp)
      state = .running
    } catch {
      state = .finished
      if hasIO { backend.stopIO() }
      if hasAggregate { backend.destroyAggregateDevice() }
      if hasTap { backend.destroyTap() }
      throw error
    }
  }

  func stop() {
    let wasRunning = state == .running
    state = .finished
    guard wasRunning else { return }
    backend.stopIO()
    backend.destroyAggregateDevice()
    backend.destroyTap()
  }
}

/// Everything `EqualizerModel` needs from the operating system.
struct EqualizerServices {
  var makeBackend: @Sendable () -> any EqualizerTapBackend
  var access: any EqualizerCaptureAccess
  var calls: any CallActivityDetector
  var routes: any EqualizerRouteObserver
  var excludedProcesses: any EqualizerExcludedProcessObserver
  var outputActivity: any EqualizerOutputActivityObserver
  var open: @MainActor @Sendable (URL) -> Void
  var buildIdentity: String
}
