import Foundation
import NotchPluginSDK
import Observation

/// Coordinates per-application process discovery, persisted volume/mute preferences, and active
/// Core Audio Process Tap sessions.
///
/// Nothing is tapped, listened to, or prompted at `start()` unless the user already connected on
/// this exact build. Taps are created only for running apps whose volume is below 100% or that are
/// muted, and torn down immediately when returned to 100% unmuted, when the app quits, or when the
/// plugin stops.
@Observable
@MainActor
final class PerAppAudioModel {
  enum Phase: Equatable {
    case notConnected
    case connecting
    case connected
  }

  static let routeSettleTime: TimeInterval = 0.25
  static let privacySettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")

  private(set) var phase = Phase.notConnected
  private(set) var isConnected = false
  private(set) var connectFailed = false
  private(set) var processes: [AudioProcessInfo] = []
  private(set) var preferences = PerAppAudioPreferences()
  private(set) var tapErrors: [String: PerAppAudioError] = [:]
  private(set) var isOutputUnsupported = false
  /// When a known-unsupported route may be retried. See `reconcileTaps`.
  @ObservationIgnored private var unsupportedRetryAfter: Date?

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: PerAppAudioServices
  @ObservationIgnored private let clock: PerAppAudioClock
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var isConnecting = false

  @ObservationIgnored private var processObservation: (any PerAppAudioObservation)?
  @ObservationIgnored private var routeObservation: (any PerAppAudioObservation)?
  @ObservationIgnored private var sessions: [String: PerAppAudioTapSession] = [:]
  @ObservationIgnored private var lastPublishedExclusions: Set<UInt32> = []

  @ObservationIgnored private var connectTask: Task<Void, Never>?
  @ObservationIgnored private var routeTask: Task<Void, Never>?

  init(context: PluginContext, services: PerAppAudioServices, clock: PerAppAudioClock) {
    self.context = context
    self.services = services
    self.clock = clock
  }

  var activeTapCount: Int { sessions.count }

  func hasActiveTap(for bundleID: String) -> Bool {
    sessions[bundleID]?.isRunning == true
  }

  func volume(for bundleID: String) -> Double {
    preferences.preference(for: bundleID).volume
  }

  func isMuted(for bundleID: String) -> Bool {
    preferences.preference(for: bundleID).isMuted
  }

  /// Restores persisted preferences. Creates no tap, listener, task, or prompt unless the user
  /// already pressed Connect on this build.
  func begin() {
    let saved =
      context.preference(PerAppAudioPreferences.self, forKey: PerAppAudioPreferences.key)
      ?? PerAppAudioPreferences()
    preferences = saved
    isConnected = saved.isConnected && saved.connectedBuild == services.buildIdentity
    if isConnected {
      startObservers()
      reconcileTaps()
    }
    refresh()
    refreshCommands()
  }

  // MARK: Connect / Disconnect

  func connect() {
    guard !isStopped, !isConnecting, !isConnected else { return }
    isConnecting = true
    connectFailed = false
    refresh()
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
        refresh()
      } else if isReady {
        setConnected(true)
      } else {
        connectFailed = true
        refresh()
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

    if connected {
      startObservers()
      reconcileTaps()
    } else {
      stopObserversAndTaps()
      processes = []
    }
    refresh()
    refreshCommands()
  }

  func openPrivacySettings() {
    guard !isStopped, let url = Self.privacySettings else { return }
    services.open(url)
  }

  // MARK: Per-App Controls

  func setVolume(_ value: Double, for bundleID: String) {
    guard !isStopped else { return }
    var pref = preferences.preference(for: bundleID)
    pref.volume = AppVolumePreference.clamp(value)
    apply(pref, for: bundleID)
  }

  func setMuted(_ isMuted: Bool, for bundleID: String) {
    guard !isStopped else { return }
    var pref = preferences.preference(for: bundleID)
    pref.isMuted = isMuted
    apply(pref, for: bundleID)
  }

  func toggleMute(for bundleID: String) {
    setMuted(!isMuted(for: bundleID), for: bundleID)
  }

  func resetApp(bundleID: String) {
    guard !isStopped else { return }
    apply(.unity, for: bundleID)
  }

  func unmuteAll() {
    guard !isStopped else { return }
    var changed = false
    for (bundleID, var pref) in preferences.appPreferences where pref.isMuted {
      pref.isMuted = false
      preferences.setPreference(pref, for: bundleID)
      changed = true
    }
    guard changed else { return }
    persistPreferences()
    reconcileTaps()
    refreshCommands()
  }

  func resetAll() {
    guard !isStopped, !preferences.appPreferences.isEmpty else { return }
    preferences.appPreferences.removeAll()
    persistPreferences()
    reconcileTaps()
    refreshCommands()
  }

  private func apply(_ pref: AppVolumePreference, for bundleID: String) {
    preferences.setPreference(pref, for: bundleID)
    persistPreferences()
    if isConnected {
      if pref.needsTap, let existing = sessions[bundleID] {
        existing.gainState.update(volume: pref.volume, isMuted: pref.isMuted)
      }
      reconcileTaps()
    }
    refreshCommands()
  }

  // MARK: Observers & Taps

  private func startObservers() {
    if processObservation == nil {
      processes = AudioProcessInfo.sorted(services.processes.currentProcesses())
      processObservation = services.processes.observe { [weak self] updated in
        self?.processesChanged(updated)
      }
    }
    if routeObservation == nil {
      routeObservation = services.routes.observe { [weak self] in
        self?.outputRouteChanged()
      }
    }
  }

  private func stopObserversAndTaps() {
    routeTask?.cancel()
    routeTask = nil
    processObservation?.cancel()
    processObservation = nil
    routeObservation?.cancel()
    routeObservation = nil
    stopAllTaps()
    tapErrors.removeAll()
    isOutputUnsupported = false
  }

  /// Stops every tap. By default it also tells the Equalizer, which must then stop excluding the
  /// processes. `publishingExclusions: false` is for a caller that rebuilds the taps in the same
  /// synchronous step and publishes the final set itself, so the Equalizer never sees an empty
  /// list in between and rebuilds its own tap once, not twice.
  private func stopAllTaps(publishingExclusions: Bool = true) {
    for session in sessions.values {
      session.stop()
    }
    sessions.removeAll()
    if publishingExclusions {
      publishExclusionsIfChanged()
    }
  }

  private func processesChanged(_ updated: [AudioProcessInfo]) {
    guard !isStopped, isConnected else { return }
    processes = AudioProcessInfo.sorted(updated)
    reconcileTaps()
  }

  private func outputRouteChanged() {
    guard !isStopped, isConnected else { return }
    routeTask?.cancel()
    let clock = clock
    routeTask = context.run { [weak self] in
      do {
        try await clock.sleep(Self.routeSettleTime)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, !isStopped, isConnected else { return }
      routeTask = nil
      isOutputUnsupported = false
      tapErrors.removeAll()
      // The new taps are built right below and `reconcileTaps()` publishes the result. Publishing
      // the empty set first would make the Equalizer rebuild its tap for nothing.
      stopAllTaps(publishingExclusions: false)
      reconcileTaps()
    }
  }

  /// How long a route that reported `.unsupportedOutputDevice` is left alone.
  static let unsupportedRetryDelay: TimeInterval = 30

  private func reconcileTaps() {
    guard !isStopped, isConnected else { return }
    // See `unsupportedRetryAfter`: a known-unsupported route is not retried until it may have gone.
    if let retryAfter = unsupportedRetryAfter, clock.now() < retryAfter { return }
    let byBundle = Dictionary(uniqueKeysWithValues: processes.map { ($0.bundleID, $0) })

    // Stop taps for apps that quit, stopped needing attenuation, or changed PID list.
    for (bundleID, session) in Array(sessions) {
      let pref = preferences.preference(for: bundleID)
      guard pref.needsTap, let info = byBundle[bundleID], !info.objectIDs.isEmpty,
        session.processObjectIDs == info.objectIDs
      else {
        session.stop()
        sessions.removeValue(forKey: bundleID)
        tapErrors.removeValue(forKey: bundleID)
        continue
      }
      session.gainState.update(volume: pref.volume, isMuted: pref.isMuted)
    }

    // Remove stale errors for apps that vanished or no longer need a tap.
    for bundleID in Array(tapErrors.keys) {
      let pref = preferences.preference(for: bundleID)
      if !pref.needsTap || byBundle[bundleID] == nil {
        tapErrors.removeValue(forKey: bundleID)
      }
    }

    var unsupportedSeen = false
    for info in processes where !info.objectIDs.isEmpty {
      let pref = preferences.preference(for: info.bundleID)
      guard pref.needsTap else { continue }
      if let existing = sessions[info.bundleID] {
        existing.gainState.update(volume: pref.volume, isMuted: pref.isMuted)
        continue
      }
      let gainState = PerAppAudioGainState(volume: pref.volume, isMuted: pref.isMuted)
      let session = PerAppAudioTapSession(
        backend: services.makeBackend(),
        processObjectIDs: info.objectIDs,
        gainState: gainState
      )
      do {
        try session.start()
        sessions[info.bundleID] = session
        tapErrors.removeValue(forKey: info.bundleID)
      } catch {
        tapErrors[info.bundleID] = error
        if error == .unsupportedOutputDevice {
          unsupportedSeen = true
        }
      }
    }

    isOutputUnsupported = unsupportedSeen
    // A duplex or composite output can never host a tap. Each attempt still creates a real process
    // tap before failing, so retrying on every process-list change and every slider tick churned
    // taps on AirPods and USB headsets. Wait for a route change before trying again.
    unsupportedRetryAfter =
      unsupportedSeen ? clock.now().addingTimeInterval(Self.unsupportedRetryDelay) : nil
    publishExclusionsIfChanged()
  }

  private func publishExclusionsIfChanged() {
    var activeIDs: Set<UInt32> = []
    for session in sessions.values where session.isRunning {
      activeIDs.formUnion(session.processObjectIDs)
    }
    guard activeIDs != lastPublishedExclusions else { return }
    lastPublishedExclusions = activeIDs
    services.exclusions.publish(excludedProcessObjectIDs: activeIDs)
  }

  // MARK: Persistence & Commands

  private func persistPreferences() {
    do {
      try context.setPreference(preferences, forKey: PerAppAudioPreferences.key)
    } catch PluginContextError.inactive {
      // Disabled meanwhile: ignore obsolete write.
    } catch {
      assertionFailure("PerAppAudioPreferences must always be encodable: \(error)")
    }
  }

  private func refresh() {
    if isConnected {
      phase = .connected
    } else if isConnecting {
      phase = .connecting
    } else {
      phase = .notConnected
    }
  }

  private func refreshCommands() {
    var commands: [PluginCommand] = []
    if preferences.appPreferences.values.contains(where: \.isMuted) {
      commands.append(
        PluginCommand(
          key: "unmute-all",
          title: L10n.string("Unmute All Apps"),
          keywords: ["audio", "mixer", "volume", "unmute"],
          systemImage: "speaker.wave.2"
        ) { [weak self] in
          self?.unmuteAll()
        }
      )
    }
    if !preferences.appPreferences.isEmpty {
      commands.append(
        PluginCommand(
          key: "reset-all",
          title: L10n.string("Reset App Volumes"),
          keywords: ["audio", "mixer", "volume", "reset"],
          systemImage: "arrow.counterclockwise"
        ) { [weak self] in
          self?.resetAll()
        }
      )
    }
    context.setCommands(commands)
  }

  // MARK: Shutdown

  /// Synchronous and idempotent: releases every task, listener, and tap immediately.
  func shutDown() {
    guard !isStopped else { return }
    isStopped = true
    connectTask?.cancel()
    connectTask = nil
    stopObserversAndTaps()
    services.exclusions.stop()
  }
}
