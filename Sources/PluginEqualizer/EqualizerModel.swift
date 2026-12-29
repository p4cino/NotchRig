import Foundation
import NotchPluginSDK
import Observation
import PluginMediaCore

/// Coordinates the 5-band system equalizer, built-in and custom presets, per-player preset bindings
/// driven by `MediaCoordinator.activeSource`, and automatic active-call bypass.
///
/// Nothing is tapped, listened to, or prompted at `start()` unless the user already connected on
/// this exact build. When an active call is detected (and `autoBypassCalls` is on), the EQ tap is
/// immediately torn down (`stopIO` → `destroyAggregateDevice` → `destroyTap`) and restored when
/// the call ends.
@Observable
@MainActor
final class EqualizerModel {
  enum Phase: Equatable {
    case notConnected
    case connecting
    case disabled
    case bypassedForCall
    case active
    case failed(EqualizerError)
  }

  static let routeSettleTime: TimeInterval = 0.25
  static let privacySettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")

  private(set) var phase = Phase.notConnected
  private(set) var isConnected = false
  private(set) var connectFailed = false
  private(set) var isCallActive = false
  private(set) var activeSourceID: String?
  private(set) var activePreset = EqualizerPreset.flat
  private(set) var preferences = EqualizerPreferences()
  private(set) var failure: EqualizerError?
  private(set) var externallyExcludedProcessCount = 0

  /// Live lock-free DSP state updated on every preset/band change and shared with the active tap.
  @ObservationIgnored let dsp = EqualizerDSPState()

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let media: MediaCoordinator
  @ObservationIgnored private let services: EqualizerServices
  @ObservationIgnored private let clock: MediaClock
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var isConnecting = false
  @ObservationIgnored private var externallyExcludedProcessIDs: Set<UInt32> = []

  @ObservationIgnored private var sourceObservation: ActiveSourceObservation?
  @ObservationIgnored private var callObservation: (any EqualizerObservation)?
  @ObservationIgnored private var routeObservation: (any EqualizerObservation)?
  @ObservationIgnored private var exclusionObservation: (any EqualizerObservation)?
  @ObservationIgnored private var outputActivityObservation: (any EqualizerObservation)?
  /// Whether the default output device is playing anything. `nil` until the first report, which is
  /// treated as "playing" so a tap that is already wanted is not delayed by one run loop.
  @ObservationIgnored private var isOutputActive = true
  @ObservationIgnored private var session: EqualizerTapSession?

  @ObservationIgnored private var connectTask: Task<Void, Never>?
  @ObservationIgnored private var routeTask: Task<Void, Never>?

  init(
    context: PluginContext,
    media: MediaCoordinator,
    services: EqualizerServices,
    clock: MediaClock
  ) {
    self.context = context
    self.media = media
    self.services = services
    self.clock = clock
  }

  var hasSession: Bool { session?.isRunning == true }

  /// Currently applied 5-band gains in dB.
  var currentGains: [Double] {
    preferences.gains(for: activePreset)
  }

  /// Attached media sources for configuring per-player preset bindings in Settings.
  var knownSources: [MediaSource] {
    media.sessions.map(\.source)
  }

  /// Restores saved preferences and observes `MediaCoordinator.activeSource`. Creates no tap,
  /// call detector listener, route listener, task, or prompt unless already connected on this build.
  func begin() {
    var saved =
      context.preference(EqualizerPreferences.self, forKey: EqualizerPreferences.key)
      ?? EqualizerPreferences()
    saved.customGains = EqualizerBand.sanitizeGains(saved.customGains)
    preferences = saved
    isConnected = saved.isConnected && saved.connectedBuild == services.buildIdentity
    activePreset = saved.defaultPreset
    dsp.updateGains(currentGains)

    sourceObservation = ActiveSourceObservation(media: media) { [weak self] source in
      self?.activeSourceChanged(source)
    }

    reconcile()
    refreshCommands()
  }

  // MARK: Connect / Disconnect

  func connect() {
    guard !isStopped, !isConnecting, !isConnected else { return }
    isConnecting = true
    connectFailed = false
    refreshPhase()
    let access = services.access
    connectTask = context.run { [weak self] in
      var isReady = false
      var isDismissed = false
      do {
        isReady =
          try await self?.context.requestAccess(to: .audioCapture) {
            await access.promptForAccess()
          } ?? false
      } catch {
        isDismissed = true
      }
      guard let self, !isStopped else { return }
      isConnecting = false
      connectTask = nil
      if isDismissed {
        refreshPhase()
      } else if isReady {
        setConnected(true)
      } else {
        connectFailed = true
        refreshPhase()
      }
    }
  }

  func disconnect() {
    guard !isStopped else { return }
    setConnected(false)
  }

  private func setConnected(_ connected: Bool) {
    isConnected = connected
    connectFailed = false
    preferences.isConnected = connected
    preferences.connectedBuild = connected ? services.buildIdentity : nil
    persistPreferences()
    reconcile()
    refreshCommands()
  }

  func openPrivacySettings() {
    guard !isStopped, let url = Self.privacySettings else { return }
    services.open(url)
  }

  // MARK: EQ Controls & Presets

  func setEnabled(_ enabled: Bool) {
    guard !isStopped, preferences.isEnabled != enabled else { return }
    preferences.isEnabled = enabled
    persistPreferences()
    reconcile()
    refreshCommands()
  }

  func toggleEnabled() {
    setEnabled(!preferences.isEnabled)
  }

  func setAutoBypassCalls(_ enabled: Bool) {
    guard !isStopped, preferences.autoBypassCalls != enabled else { return }
    preferences.autoBypassCalls = enabled
    persistPreferences()
    reconcile()
  }

  /// Manually selects a preset. If the active player currently has a binding, this updates the
  /// player's binding too; otherwise it updates `preferences.defaultPreset`.
  func selectPreset(_ preset: EqualizerPreset) {
    guard !isStopped else { return }
    if let activeSourceID, preferences.playerPresets[activeSourceID] != nil {
      preferences.playerPresets[activeSourceID] = preset
    } else {
      preferences.defaultPreset = preset
    }
    applyPreset(preset)
    persistPreferences()
    refreshCommands()
  }

  /// Adjusts one band (`0..<5`), clamping to `-12...+12 dB`. Switches to `.custom` automatically
  /// (seeding `customGains` from the active built-in preset so other bands stay intact).
  func setBandGain(index: Int, db: Double) {
    guard !isStopped, index >= 0, index < EqualizerBand.all.count else { return }
    var gains =
      activePreset == .custom ? EqualizerBand.sanitizeGains(preferences.customGains) : currentGains
    gains[index] = EqualizerBand.clampGain(db)
    preferences.customGains = gains
    if activePreset != .custom {
      if let activeSourceID, preferences.playerPresets[activeSourceID] != nil {
        preferences.playerPresets[activeSourceID] = .custom
      } else {
        preferences.defaultPreset = .custom
      }
      activePreset = .custom
    }
    dsp.updateGains(gains)
    persistPreferences()
  }

  func resetFlat() {
    guard !isStopped else { return }
    preferences.customGains = EqualizerPreset.flat.gains
    selectPreset(.flat)
  }

  func setPlayerBinding(sourceID: String, preset: EqualizerPreset?) {
    guard !isStopped else { return }
    if let preset {
      preferences.playerPresets[sourceID] = preset
    } else {
      preferences.playerPresets.removeValue(forKey: sourceID)
    }
    persistPreferences()
    if activeSourceID == sourceID {
      let target = preset ?? preferences.defaultPreset
      applyPreset(target)
    }
  }

  func playerBinding(for sourceID: String) -> EqualizerPreset? {
    preferences.playerPresets[sourceID]
  }

  private func applyPreset(_ preset: EqualizerPreset) {
    activePreset = preset
    dsp.updateGains(preferences.gains(for: preset))
  }

  private func activeSourceChanged(_ source: MediaSource.ID?) {
    guard !isStopped else { return }
    let nextID = source?.rawValue
    activeSourceID = nextID
    if let nextID, let bound = preferences.playerPresets[nextID] {
      applyPreset(bound)
    } else {
      applyPreset(preferences.defaultPreset)
    }
  }

  // MARK: Call Bypass & Tap Lifecycle

  private func callActivityChanged(_ active: Bool) {
    guard !isStopped, isCallActive != active else { return }
    isCallActive = active
    reconcile()
  }

  private func outputRouteChanged() {
    guard !isStopped, isConnected, preferences.isEnabled else { return }
    routeTask?.cancel()
    let clock = clock
    routeTask = context.run { [weak self] in
      do {
        try await clock.sleep(Self.routeSettleTime)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, !isStopped, isConnected, preferences.isEnabled else {
        return
      }
      routeTask = nil
      failure = nil
      closeSession()
      reconcile()
    }
  }

  private func externallyExcludedChanged(_ objectIDs: Set<UInt32>) {
    guard !isStopped, objectIDs != externallyExcludedProcessIDs else { return }
    externallyExcludedProcessIDs = objectIDs
    externallyExcludedProcessCount = objectIDs.count
    if let session, session.excludedProcessObjectIDs != objectIDs {
      closeSession()
      reconcile()
    }
  }

  private func outputActivityChanged(_ isActive: Bool) {
    guard !isStopped, isActive != isOutputActive else { return }
    isOutputActive = isActive
    reconcile()
  }

  private func reconcile() {
    guard !isStopped else { return }

    let shouldObserveSystem = isConnected && preferences.isEnabled
    if shouldObserveSystem {
      if callObservation == nil {
        isCallActive = services.calls.isCallActive
        callObservation = services.calls.observe { [weak self] active in
          self?.callActivityChanged(active)
        }
      }
      if routeObservation == nil {
        routeObservation = services.routes.observe { [weak self] in
          self?.outputRouteChanged()
        }
      }
      if exclusionObservation == nil {
        exclusionObservation = services.excludedProcesses.observe { [weak self] ids in
          self?.externallyExcludedChanged(ids)
        }
      }
      if outputActivityObservation == nil {
        outputActivityObservation = services.outputActivity.observe { [weak self] isActive in
          self?.outputActivityChanged(isActive)
        }
      }
    } else {
      stopSystemObservers()
      isCallActive = false
    }

    // The tap is only worth running while the output device plays something. Otherwise the private
    // aggregate device and its IO proc keep waking the CPU on an idle, locked or silent Mac.
    let shouldRunTap =
      shouldObserveSystem && isOutputActive
      && !(preferences.autoBypassCalls && isCallActive)
    if shouldRunTap {
      if session == nil {
        openSession()
      }
    } else {
      closeSession()
      failure = nil
    }

    refreshPhase()
  }

  private func openSession() {
    let newSession = EqualizerTapSession(backend: services.makeBackend(), dsp: dsp)
    do {
      try newSession.start(
        gains: currentGains, excludedProcessObjectIDs: externallyExcludedProcessIDs)
      session = newSession
      failure = nil
    } catch {
      failure = error
      session = nil
    }
  }

  private func closeSession() {
    session?.stop()
    session = nil
  }

  private func stopSystemObservers() {
    routeTask?.cancel()
    routeTask = nil
    callObservation?.cancel()
    callObservation = nil
    routeObservation?.cancel()
    routeObservation = nil
    exclusionObservation?.cancel()
    exclusionObservation = nil
    outputActivityObservation?.cancel()
    outputActivityObservation = nil
    externallyExcludedProcessIDs.removeAll()
    externallyExcludedProcessCount = 0
  }

  // MARK: Persistence, Phase & Commands

  private func persistPreferences() {
    do {
      try context.setPreference(preferences, forKey: EqualizerPreferences.key)
    } catch PluginContextError.inactive {
      // Disabled meanwhile: ignore obsolete write.
    } catch {
      assertionFailure("EqualizerPreferences must always be encodable: \(error)")
    }
  }

  private func refreshPhase() {
    let next: Phase
    if !isConnected {
      next = isConnecting ? .connecting : .notConnected
    } else if !preferences.isEnabled {
      next = .disabled
    } else if preferences.autoBypassCalls && isCallActive {
      next = .bypassedForCall
    } else if session != nil {
      next = .active
    } else if let failure {
      next = .failed(failure)
    } else {
      next = .disabled
    }
    if next != phase {
      phase = next
    }
  }

  private func refreshCommands() {
    var commands: [PluginCommand] = [
      PluginCommand(
        key: "toggle",
        title: preferences.isEnabled
          ? L10n.string("Disable Equalizer") : L10n.string("Enable Equalizer"),
        keywords: ["eq", "equalizer", "audio", "toggle"],
        systemImage: "slider.horizontal.3"
      ) { [weak self] in
        self?.toggleEnabled()
      }
    ]
    for preset in EqualizerPreset.builtIn {
      commands.append(
        PluginCommand(
          key: "preset.\(preset.rawValue)",
          title: L10n.format("EQ Preset: %@", preset.displayName),
          keywords: ["eq", "equalizer", "preset", preset.displayName.lowercased()],
          systemImage: "dial.medium"
        ) { [weak self] in
          self?.selectPreset(preset)
        }
      )
    }
    context.setCommands(commands)
  }

  // MARK: Shutdown

  /// Synchronous and idempotent: tears down every observer, task, and audio tap immediately.
  func shutDown() {
    guard !isStopped else { return }
    isStopped = true
    connectTask?.cancel()
    connectTask = nil
    sourceObservation?.stop()
    sourceObservation = nil
    stopSystemObservers()
    closeSession()
  }
}
