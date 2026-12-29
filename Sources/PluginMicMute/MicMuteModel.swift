import Foundation
import NotchPluginSDK
import Observation

/// Mirrors the default microphone's mute state into one command and one Live Activity.
///
/// Nothing polls and no task runs: CoreAudio calls back on every change, so the model only reacts.
@Observable
@MainActor
final class MicMuteModel {
  enum Status: Equatable, Sendable {
    case unavailable
    case disabled
    case suspended(GlobalShortcut)
    case registered(GlobalShortcut)
    case conflict(GlobalShortcut, osStatus: Int32)
  }

  static let commandKey = "toggle"
  static let activityKey = "muted"
  static let shortcutPreferenceKey = "shortcut"

  private(set) var state: MicrophoneState
  private(set) var lastError: MicrophoneError?
  private(set) var shortcut: GlobalShortcut?
  private(set) var status: Status

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let control: any MicrophoneControl
  @ObservationIgnored private let hotkeyRegistrar: any GlobalHotkeyRegistrar
  @ObservationIgnored private var observation: (any MicrophoneObservation)?
  @ObservationIgnored private var isRecording = false
  /// Set once by `shutDown()`. Late calls check it, so a stopped model cannot change anything.
  @ObservationIgnored private var isShutDown = false

  init(
    context: PluginContext,
    control: any MicrophoneControl,
    hotkeyRegistrar: any GlobalHotkeyRegistrar = UnavailableGlobalHotkeyRegistrar()
  ) {
    self.context = context
    self.control = control
    self.hotkeyRegistrar = hotkeyRegistrar

    let stored = context.preference(GlobalShortcut.self, forKey: Self.shortcutPreferenceKey)
    if let stored, !stored.isValid {
      shortcut = nil
      try? context.setPreference(
        Optional<GlobalShortcut>.none, forKey: Self.shortcutPreferenceKey)
    } else {
      shortcut = stored
    }
    status = hotkeyRegistrar.isAvailable ? .disabled : .unavailable

    state = control.state
    observation = control.observe { [weak self] in self?.refresh() }
    // A change between the first read and the subscription would otherwise go unnoticed.
    state = control.state
    publish()
    reconcile()
  }

  var isHotkeyAvailable: Bool {
    hotkeyRegistrar.isAvailable
  }

  // MARK: Actions

  /// Toggles microphone mute. One entry point for the palette and the global shortcut: the two used
  /// to differ in whether they checked `context.isActive`, so a command fired in the same turn the
  /// plugin was disabled could still act.
  func toggle() {
    guard !isShutDown, context.isActive else { return }
    switch state {
    case .live: setMuted(true)
    case .muted: setMuted(false)
    case .unavailable: break
    }
  }

  func setMuted(_ isMuted: Bool) {
    guard !isShutDown, state != .unavailable else { return }
    do {
      try control.setMuted(isMuted)
      lastError = nil
    } catch {
      lastError = (error as? MicrophoneError) ?? .unavailable
    }
    // The device is the source of truth, so the state is read back even after a failure.
    refresh()
  }

  /// Persists a valid global shortcut (or `nil` to clear) and reconciles OS registration.
  ///
  /// Invalid shortcuts are ignored without changing persisted settings or active registration.
  func setShortcut(_ newShortcut: GlobalShortcut?) {
    guard !isShutDown else { return }
    if let newShortcut, !newShortcut.isValid {
      return
    }
    shortcut = newShortcut
    do {
      try context.setPreference(newShortcut, forKey: Self.shortcutPreferenceKey)
    } catch PluginContextError.inactive {
      return
    } catch {
      assertionFailure("GlobalShortcut must always be encodable: \(error)")
    }
    reconcile()
  }

  /// Suspends the active global shortcut while recording a new combination so pressing it does
  /// not immediately toggle the microphone.
  func setRecording(_ isRecording: Bool) {
    guard !isShutDown, self.isRecording != isRecording else { return }
    self.isRecording = isRecording
    reconcile()
  }

  /// Synchronizes OS hotkey registration with persisted settings, availability, and recording.
  func reconcile() {
    guard !isShutDown else { return }
    guard hotkeyRegistrar.isAvailable else {
      unregisterHotkeyIfNeeded()
      status = .unavailable
      return
    }
    guard let desired = shortcut, desired.isValid else {
      unregisterHotkeyIfNeeded()
      status = .disabled
      return
    }
    guard !isRecording else {
      unregisterHotkeyIfNeeded()
      status = .suspended(desired)
      return
    }
    if status == .registered(desired) { return }

    unregisterHotkeyIfNeeded()
    switch hotkeyRegistrar.register(desired, onTrigger: { [weak self] in self?.handleTrigger() }) {
    case .success:
      status = .registered(desired)
    case .failure(.conflict(let osStatus)):
      status = .conflict(desired, osStatus: osStatus)
    case .failure(.unavailable):
      status = .unavailable
    case .failure(.invalidShortcut):
      status = .disabled
    }
  }

  /// Re-reads the device. Called by the observation and after every `setMuted`.
  func refresh() {
    guard !isShutDown else { return }
    let current = control.state
    guard current != state else { return }
    state = current
    publish()
  }

  func shutDown() {
    guard !isShutDown else { return }
    isShutDown = true
    isRecording = false
    observation?.cancel()
    observation = nil
    hotkeyRegistrar.unregister()
    status = hotkeyRegistrar.isAvailable ? .disabled : .unavailable
    context.endActivity(key: Self.activityKey)
  }

  // MARK: Hotkey

  /// Whether the OS currently holds a registration for this model's shortcut. Derived from
  /// `status`, which is the one place that records it.
  private var isHotkeyRegistered: Bool {
    if case .registered = status { return true }
    return false
  }

  private func unregisterHotkeyIfNeeded() {
    guard isHotkeyRegistered else { return }
    hotkeyRegistrar.unregister()
  }

  private func handleTrigger() {
    guard !isShutDown, context.isActive, !isRecording, isHotkeyRegistered else { return }
    toggle()
  }

  // MARK: Publishing

  private func publish() {
    context.setCommands(commands)
    if state == .muted {
      context.publish(mutedActivity)
    } else {
      context.endActivity(key: Self.activityKey)
    }
  }

  /// Offers the toggle only while there is a device to toggle.
  private var commands: [PluginCommand] {
    guard state != .unavailable else { return [] }
    let isMuted = state == .muted
    return [
      PluginCommand(
        key: Self.commandKey,
        title: isMuted ? L10n.string("Unmute Microphone") : L10n.string("Mute Microphone"),
        keywords: ["mic", "microphone", "mute", "unmute", "call"],
        systemImage: isMuted ? "mic" : "mic.slash"
      ) { [weak self] in
        self?.toggle()
      }
    ]
  }

  /// Shown only while muted. Meetings are where a muted microphone is most often forgotten.
  private var mutedActivity: LiveActivity {
    LiveActivity(
      key: Self.activityKey,
      title: L10n.string("Microphone Muted"),
      systemImage: "mic.slash.fill",
      content: .text(L10n.string("Muted")),
      priority: .standard,
      relevantContexts: [.meeting],
      action: LiveActivity.Action(title: L10n.string("Unmute"), commandKey: Self.commandKey)
    )
  }
}
