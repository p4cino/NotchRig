import Foundation
import NotchPluginSDK
import Observation

/// Coordinates Cleaning Lock permissions, state machine, overlay guard, timeout task, and Live
/// Activity lifecycle.
///
/// Guarantees:
/// - Zero tap, overlay, prompt, or background task at `start()`.
/// - Lazy Accessibility request ONLY when the user starts Cleaning Lock.
/// - Fail-open on tap creation failure, tap disable, secure event input, sleep, display changes,
///   and `stop()`.
/// - Hard-capped auto-unlock timeout (`30...300` s) enforced on a monotonic clock.
@Observable
@MainActor
public final class CleaningLockModel {
  static let configurationKey = "configuration"
  static let activityKey = "cleaning-lock"

  public var configuration: CleaningLockConfiguration {
    didSet {
      let clamped = CleaningLockConfiguration.clampAutoUnlockSeconds(
        configuration.autoUnlockSeconds)
      if configuration.autoUnlockSeconds != clamped {
        configuration.autoUnlockSeconds = clamped
      }
      if configuration != oldValue {
        saveConfiguration()
      }
    }
  }

  public private(set) var state: CleaningLockState = .unlocked
  public private(set) var notice: String?

  public var isLocked: Bool { state.isLocked }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let inputGuard: any CleaningLockGuard
  @ObservationIgnored private let permissions: any CleaningLockPermissionClient
  @ObservationIgnored private let clock: CleaningLockClock
  @ObservationIgnored private var machine = CleaningLockStateMachine()
  @ObservationIgnored private var timeoutTask: Task<Void, Never>?
  @ObservationIgnored private var sessionID = UUID()
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    inputGuard: any CleaningLockGuard,
    permissions: any CleaningLockPermissionClient,
    clock: CleaningLockClock
  ) {
    self.context = context
    self.inputGuard = inputGuard
    self.permissions = permissions
    self.clock = clock
    self.configuration =
      context.preference(CleaningLockConfiguration.self, forKey: Self.configurationKey)
      ?? CleaningLockConfiguration()
    refreshCommands()
  }

  /// Requests Accessibility lazily if needed and activates Cleaning Lock.
  public func startLock() async {
    guard !isStopped, context.isActive, !state.isLocked else { return }

    let currentAttemptSession = sessionID
    let granted: Bool
    do {
      granted = try await context.requestAccess(to: .accessibility) { [permissions] in
        if permissions.isTrusted() { return true }
        return permissions.requestAccess()
      }
    } catch PluginContextError.inactive, is CancellationError {
      return
    } catch {
      notice = L10n.string("Could not verify Accessibility permission.")
      return
    }

    guard !isStopped, context.isActive, sessionID == currentAttemptSession, !state.isLocked else {
      return
    }
    guard granted else {
      notice = L10n.string(
        "Allow Accessibility in System Settings › Privacy & Security to use Cleaning Lock.")
      return
    }

    if inputGuard.isSecureEventInputEnabled() {
      machine.failOpen(reason: .secureEventInputActive)
      notice = CleaningLockUnlockReason.secureEventInputActive.message
      return
    }

    let clampedSeconds = CleaningLockConfiguration.clampAutoUnlockSeconds(
      configuration.autoUnlockSeconds)
    let wallNow = clock.now()
    let monotonicNow = clock.uptime()
    let newSessionID = UUID()
    sessionID = newSessionID

    let transition = machine.lock(
      requestedSeconds: clampedSeconds,
      wallNow: wallNow,
      monotonicNow: monotonicNow
    )
    guard case .locked = transition,
      case .locked(let startedAt, let autoUnlockAt, _) = machine.state
    else { return }

    // Activate the guard BEFORE showing the locked Live Activity so creation failure fails open
    // cleanly without ever flashing a locked state.
    let activated = inputGuard.activate(autoUnlockAt: autoUnlockAt, clock: clock) {
      [weak self] event in
      self?.handleGuardEvent(event, sessionID: newSessionID)
    }
    guard activated else {
      inputGuard.deactivate()
      _ = machine.failOpen(reason: .tapCreationFailed)
      state = .unlocked
      notice = CleaningLockUnlockReason.tapCreationFailed.message
      refreshCommands()
      return
    }

    guard !isStopped, context.isActive, sessionID == newSessionID else {
      inputGuard.deactivate()
      return
    }

    state = .locked(startedAt: startedAt, autoUnlockAt: autoUnlockAt, escapeCount: 0)
    notice = nil
    publishActivity(startedAt: startedAt, autoUnlockAt: autoUnlockAt, escapeCount: 0)
    refreshCommands()
    startTimeoutTask(sessionID: newSessionID)
  }

  /// Immediately unlocks the session for any user action or safety trigger.
  public func unlock(reason: CleaningLockUnlockReason = .userAction) {
    guard state.isLocked || reason == .pluginStopped else { return }
    timeoutTask?.cancel()
    timeoutTask = nil
    sessionID = UUID()
    inputGuard.deactivate()
    _ = machine.failOpen(reason: reason)
    state = .unlocked
    if reason != .pluginStopped {
      notice = reason.message
      context.endActivity(key: Self.activityKey)
      refreshCommands()
    }
  }

  /// Synchronously releases the tap, overlays, observers, timeout task, commands, and activity.
  public func stop() {
    isStopped = true
    sessionID = UUID()
    timeoutTask?.cancel()
    timeoutTask = nil
    inputGuard.deactivate()
    _ = machine.failOpen(reason: .pluginStopped)
    state = .unlocked
    context.endActivity(key: Self.activityKey)
    context.setCommands([])
  }

  private func handleGuardEvent(_ event: CleaningLockGuardEvent, sessionID eventSessionID: UUID) {
    guard !isStopped, context.isActive, sessionID == eventSessionID, state.isLocked else { return }

    switch event {
    case .escapeKeyDown(let isAutoRepeat, let monotonicNow, let triggeredFailsafe):
      if triggeredFailsafe {
        unlock(reason: .escapeFailsafe)
        return
      }
      let transition = machine.recordEscapeKeyDown(
        monotonicNow: monotonicNow,
        isAutoRepeat: isAutoRepeat
      )
      switch transition {
      case .unlocked(let reason):
        unlock(reason: reason)
      case .escapeProgress(let count, let required):
        state = machine.state
        if case .locked(let startedAt, let autoUnlockAt, _) = state {
          inputGuard.updateOverlay(
            escapeCount: count,
            requiredEscapes: required,
            autoUnlockAt: autoUnlockAt
          )
          publishActivity(startedAt: startedAt, autoUnlockAt: autoUnlockAt, escapeCount: count)
        }
      case .ignored, .locked:
        break
      }
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      unlock(reason: .tapDisabled)
    case .systemSleep:
      unlock(reason: .systemSleep)
    case .displayConfigurationChanged:
      unlock(reason: .displayConfigurationChanged)
    }
  }

  private func startTimeoutTask(sessionID activeSessionID: UUID) {
    timeoutTask?.cancel()
    timeoutTask = context.run { [weak self, clock] in
      while !Task.isCancelled {
        guard let self, !self.isStopped, self.sessionID == activeSessionID, self.state.isLocked
        else { return }
        guard let remaining = self.machine.remainingTimeout(monotonicNow: clock.uptime())
        else { return }
        if remaining <= 0 {
          self.unlock(reason: .timeout)
          return
        }
        do {
          try await clock.sleep(remaining)
        } catch {
          return
        }
        guard !Task.isCancelled, !self.isStopped, self.sessionID == activeSessionID else { return }
        if case .unlocked(let reason) = self.machine.checkTimeout(
          monotonicNow: clock.uptime())
        {
          self.unlock(reason: reason)
          return
        }
      }
    }
  }

  private func publishActivity(startedAt: Date, autoUnlockAt: Date, escapeCount: Int) {
    let title =
      escapeCount > 0
      ? L10n.format(
        "Cleaning Lock (%lld/%lld Esc)", escapeCount, CleaningLockEscapeTracker.requiredPresses)
      : L10n.string("Cleaning Lock")
    let activity = LiveActivity(
      key: Self.activityKey,
      title: title,
      systemImage: "lock.shield",
      content: .countdown(startedAt...autoUnlockAt),
      priority: .critical,
      action: LiveActivity.Action(
        title: L10n.string("Unlock"), commandKey: "cleaning-lock.unlock")
    )
    context.publish(activity)
  }

  private func refreshCommands() {
    var commands = [
      PluginCommand(
        key: "cleaning-lock.start",
        title: L10n.string("Start Cleaning Lock"),
        keywords: ["clean", "keyboard", "lock", "wipe", "screen"],
        systemImage: "lock.shield"
      ) { [weak self] in
        guard let self else { return }
        self.context.run { [weak self] in
          await self?.startLock()
        }
      }
    ]
    if state.isLocked {
      commands.append(
        PluginCommand(
          key: "cleaning-lock.unlock",
          title: L10n.string("Unlock Cleaning Lock"),
          keywords: ["clean", "unlock", "keyboard", "escape"],
          systemImage: "lock.open"
        ) { [weak self] in
          self?.unlock(reason: .userAction)
        }
      )
    }
    context.setCommands(commands)
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // Settings view can emit one final update during teardown.
    } catch {
      assertionFailure("CleaningLockConfiguration must be encodable: \(error)")
    }
  }
}
