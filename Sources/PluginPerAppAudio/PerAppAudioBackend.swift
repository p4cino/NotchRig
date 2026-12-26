import Foundation

/// Injectable clock for route-change debouncing so tests use a manual clock with zero sleeps.
struct PerAppAudioClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}

/// A cancellable event subscription. `cancel()` is synchronous and idempotent, and no callback runs
/// after it returns.
@MainActor
protocol PerAppAudioObservation: AnyObject {
  func cancel()
}

/// Discovers running audio processes via Core Audio `kAudioHardwarePropertyProcessObjectList`.
@MainActor
protocol PerAppAudioProcessObserver: AnyObject {
  func currentProcesses() -> [AudioProcessInfo]
  func observe(_ onChange: @escaping @MainActor ([AudioProcessInfo]) -> Void)
    -> any PerAppAudioObservation
}

/// Observes changes to the default output device so active taps can rebuild cleanly.
@MainActor
protocol PerAppAudioRouteObserver: AnyObject {
  func observe(_ onChange: @escaping @MainActor () -> Void) -> any PerAppAudioObservation
}

/// Triggers the System Audio Recording prompt. Called only after the user presses Connect.
protocol PerAppAudioCaptureAccess: Sendable {
  /// Returns `true` when the probe pipeline could be created. macOS offers no public API to read
  /// whether the user allowed or denied recording.
  func promptForAccess() async -> Bool
}

/// One Core Audio call per method for a single per-app tap session.
protocol PerAppAudioTapBackend: AnyObject {
  func createTap(processObjectIDs: [UInt32]) throws(PerAppAudioError)
  func readFormat() throws(PerAppAudioError) -> PerAppAudioTapFormat
  func createAggregateDevice() throws(PerAppAudioError)
  func startIO(gainState: PerAppAudioGainState) throws(PerAppAudioError)
  func stopIO()
  func destroyAggregateDevice()
  func destroyTap()
}

/// Single-use session enforcing teardown order `stopIO` → `destroyAggregateDevice` → `destroyTap`
/// on `stop()`, failed `start()`, and `deinit`.
final class PerAppAudioTapSession {
  private enum State {
    case idle
    case running
    case finished
  }

  let gainState: PerAppAudioGainState
  let processObjectIDs: [UInt32]
  private let backend: any PerAppAudioTapBackend
  private var state = State.idle

  init(
    backend: any PerAppAudioTapBackend,
    processObjectIDs: [UInt32],
    gainState: PerAppAudioGainState
  ) {
    self.backend = backend
    self.processObjectIDs = processObjectIDs
    self.gainState = gainState
  }

  deinit {
    stop()
  }

  var isRunning: Bool { state == .running }

  func start() throws(PerAppAudioError) {
    guard state == .idle else { return }
    var hasTap = false
    var hasAggregate = false
    var hasIO = false
    do {
      try backend.createTap(processObjectIDs: processObjectIDs)
      hasTap = true
      _ = try backend.readFormat()
      try backend.createAggregateDevice()
      hasAggregate = true
      hasIO = true
      try backend.startIO(gainState: gainState)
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

/// Publishes process object IDs currently tapped by `PluginPerAppAudio` so peer audio plugins in
/// the same app process (such as `PluginEqualizer`) can exclude them from global taps.
@MainActor
protocol PerAppAudioTapExclusionPublisher: AnyObject {
  func publish(excludedProcessObjectIDs: Set<UInt32>)
  func stop()
}

/// Everything `PerAppAudioModel` needs from the operating system.
struct PerAppAudioServices {
  var makeBackend: @Sendable () -> any PerAppAudioTapBackend
  var access: any PerAppAudioCaptureAccess
  var processes: any PerAppAudioProcessObserver
  var routes: any PerAppAudioRouteObserver
  var exclusions: any PerAppAudioTapExclusionPublisher
  var open: @MainActor @Sendable (URL) -> Void
  /// Identifies the current build so an ad-hoc rebuild asks for Connect again instead of silently
  /// starting taps against a revoked TCC grant.
  var buildIdentity: String
}
