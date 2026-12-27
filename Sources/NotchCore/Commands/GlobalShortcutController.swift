import Foundation
import Observation

/// Failure returned by a `GlobalShortcutRegistrar` when registering a shortcut.
public enum GlobalShortcutRegistrationError: Error, Equatable, Sendable {
  /// The OS rejected the shortcut (commonly because another app or system feature owns it).
  case conflict(osStatus: Int32)
  /// Global shortcut registration is unavailable in the current environment.
  case unavailable
}

/// Platform abstraction for registering one global shortcut without Accessibility permission.
@MainActor
public protocol GlobalShortcutRegistrar: AnyObject {
  var isAvailable: Bool { get }
  func register(
    _ shortcut: GlobalShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, GlobalShortcutRegistrationError>
  func unregister()
}

/// Fallback registrar used on platforms or tests without global hotkey support.
@MainActor
public final class UnavailableGlobalShortcutRegistrar: GlobalShortcutRegistrar {
  public init() {}

  public var isAvailable: Bool { false }

  public func register(
    _ shortcut: GlobalShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, GlobalShortcutRegistrationError> {
    .failure(.unavailable)
  }

  public func unregister() {}
}

/// Observable controller managing the Command Palette global shortcut lifecycle.
///
/// The controller stays idle when no shortcut is configured, temporarily suspends registration
/// while the user records a new shortcut, and drops any late trigger callbacks after `shutDown()`.
@Observable
@MainActor
public final class GlobalShortcutController {
  public enum Status: Equatable, Sendable {
    case unavailable
    case disabled
    case suspended(GlobalShortcut)
    case registered(GlobalShortcut)
    case conflict(GlobalShortcut, osStatus: Int32)
  }

  public private(set) var status: Status

  @ObservationIgnored private let settings: NotchSettings
  @ObservationIgnored private let registrar: any GlobalShortcutRegistrar
  @ObservationIgnored private var triggerHandler: (@MainActor @Sendable () -> Void)?
  @ObservationIgnored private var activeShortcut: GlobalShortcut?
  @ObservationIgnored private var isRecording = false
  @ObservationIgnored private var isShutDown = false

  public init(settings: NotchSettings, registrar: any GlobalShortcutRegistrar) {
    self.settings = settings
    self.registrar = registrar
    status = registrar.isAvailable ? .disabled : .unavailable
  }

  public var shortcut: GlobalShortcut? {
    settings.values.commandPaletteShortcut
  }

  public var isAvailable: Bool {
    registrar.isAvailable
  }

  /// Installs the action invoked when the registered global shortcut fires.
  public func setTriggerHandler(_ handler: @escaping @MainActor @Sendable () -> Void) {
    guard !isShutDown else { return }
    triggerHandler = handler
  }

  /// Persists a valid shortcut (or `nil` to clear) and reconciles OS registration.
  ///
  /// Invalid shortcuts are ignored without changing persisted settings or active registration.
  public func setShortcut(_ shortcut: GlobalShortcut?) {
    guard !isShutDown else { return }
    if let shortcut, !shortcut.isValid {
      return
    }
    settings.values.commandPaletteShortcut = shortcut
    reconcile()
  }

  /// Suspends the active global shortcut while recording a new combination so pressing it does
  /// not immediately toggle the Command Palette.
  public func setRecording(_ isRecording: Bool) {
    guard !isShutDown, self.isRecording != isRecording else { return }
    self.isRecording = isRecording
    reconcile()
  }

  /// Synchronizes OS registration with persisted settings, availability, and recording state.
  public func reconcile() {
    guard !isShutDown else { return }
    guard registrar.isAvailable else {
      unregisterIfNeeded()
      status = .unavailable
      return
    }
    guard let desired = settings.values.commandPaletteShortcut, desired.isValid else {
      unregisterIfNeeded()
      status = .disabled
      return
    }
    guard !isRecording else {
      unregisterIfNeeded()
      status = .suspended(desired)
      return
    }
    if activeShortcut == desired, status == .registered(desired) {
      return
    }

    unregisterIfNeeded()
    switch registrar.register(desired, onTrigger: { [weak self] in self?.handleTrigger() }) {
    case .success:
      activeShortcut = desired
      status = .registered(desired)
    case .failure(.conflict(let osStatus)):
      activeShortcut = nil
      status = .conflict(desired, osStatus: osStatus)
    case .failure(.unavailable):
      activeShortcut = nil
      status = .unavailable
    }
  }

  /// Synchronously unregisters the shortcut and clears the trigger handler.
  public func shutDown() {
    isShutDown = true
    isRecording = false
    triggerHandler = nil
    activeShortcut = nil
    registrar.unregister()
    status = registrar.isAvailable ? .disabled : .unavailable
  }

  private func unregisterIfNeeded() {
    guard activeShortcut != nil else { return }
    activeShortcut = nil
    registrar.unregister()
  }

  private func handleTrigger() {
    guard !isShutDown, !isRecording, activeShortcut != nil else { return }
    triggerHandler?()
  }
}
