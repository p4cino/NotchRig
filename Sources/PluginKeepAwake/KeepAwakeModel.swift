import Foundation
import NotchPluginSDK
import Observation

/// State and behaviour of Keep Awake: at most one active sleep assertion and expiration task.
@Observable
@MainActor
final class KeepAwakeModel {
  struct Session: Hashable, Sendable {
    var preset: KeepAwakePreset
    var mode: KeepAwakeMode
    var startedAt: Date
    var endsAt: Date?
  }

  static let preferencesKey = "preferences"
  static let activityKey = "active"
  static let defaultExtendInterval: TimeInterval = 15 * 60

  private(set) var session: Session?
  private(set) var lastError: String?
  var isActive: Bool { session != nil }

  var preferences: KeepAwakePreferences {
    didSet {
      guard !isRevertingPreference, preferences != oldValue else { return }
      if preferences.mode != oldValue.mode, let current = session,
        !reacquire(for: preferences.mode, current: current)
      {
        isRevertingPreference = true
        preferences.mode = oldValue.mode
        isRevertingPreference = false
      }
      if preferences != oldValue {
        savePreferences()
      }
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let driver: any SleepAssertionDriver
  @ObservationIgnored private let time: KeepAwakeTimeSource
  @ObservationIgnored private var activeToken: (any SleepAssertionToken)?
  @ObservationIgnored private var isRevertingPreference = false
  /// Waits for a timed session to expire. At most one exists, and none when idle or indefinite.
  @ObservationIgnored private var expirationTask: Task<Void, Never>?

  init(
    context: PluginContext,
    driver: any SleepAssertionDriver,
    time: KeepAwakeTimeSource
  ) {
    self.context = context
    self.driver = driver
    self.time = time
    preferences = context.preference(forKey: Self.preferencesKey) ?? KeepAwakePreferences()
    refreshCommands()
  }

  // MARK: Session lifecycle

  /// Starts or switches Keep Awake. Acquires the new assertion before releasing the previous one
  /// so a failure never leaves the user unprotected.
  func activate(preset: KeepAwakePreset? = nil, mode: KeepAwakeMode? = nil) {
    let targetPreset = preset ?? preferences.defaultPreset
    let targetMode = mode ?? preferences.mode
    let reason = Self.assertionReason(preset: targetPreset, mode: targetMode)

    let newToken: any SleepAssertionToken
    do {
      newToken = try driver.acquire(mode: targetMode, reason: reason)
    } catch {
      lastError = Self.errorMessage(for: error)
      return
    }

    activeToken?.release()
    activeToken = newToken
    expirationTask?.cancel()
    expirationTask = nil
    lastError = nil

    let now = time.now()
    let endsAt = targetPreset.duration.map { now.addingTimeInterval($0) }
    session = Session(preset: targetPreset, mode: targetMode, startedAt: now, endsAt: endsAt)
    publishActivity()
    refreshCommands()
    scheduleExpiration()
  }

  /// Stops Keep Awake and releases the active sleep assertion synchronously.
  func deactivate() {
    expirationTask?.cancel()
    expirationTask = nil
    activeToken?.release()
    activeToken = nil
    session = nil
    lastError = nil
    context.endActivity(key: Self.activityKey)
    refreshCommands()
  }

  func toggle() {
    if isActive {
      deactivate()
    } else {
      activate()
    }
  }

  /// Extends an active timed session by `interval` seconds. Ignores invalid or indefinite calls.
  func extend(by interval: TimeInterval = defaultExtendInterval) {
    guard var current = session, let endsAt = current.endsAt, interval.isFinite, interval > 0 else {
      return
    }
    let now = time.now()
    let base = max(endsAt, now)
    current.endsAt = base.addingTimeInterval(interval)
    session = current
    publishActivity()
    scheduleExpiration()
    refreshCommands()
  }

  /// Releases resources synchronously when the plugin stops.
  func stop() {
    deactivate()
  }

  // MARK: Internals

  private var remainingTime: TimeInterval? {
    session?.endsAt.map { $0.timeIntervalSince(time.now()) }
  }

  @discardableResult
  private func reacquire(for newMode: KeepAwakeMode, current: Session) -> Bool {
    let reason = Self.assertionReason(preset: current.preset, mode: newMode)
    let newToken: any SleepAssertionToken
    do {
      newToken = try driver.acquire(mode: newMode, reason: reason)
    } catch {
      lastError = Self.errorMessage(for: error)
      return false
    }

    activeToken?.release()
    activeToken = newToken
    lastError = nil
    var updated = current
    updated.mode = newMode
    session = updated
    publishActivity()
    refreshCommands()
    return true
  }

  private func scheduleExpiration() {
    expirationTask?.cancel()
    expirationTask = nil
    guard session?.endsAt != nil else { return }
    expirationTask = context.run { [weak self, time] in
      // Loops because the system clock may be set back while waiting.
      while !Task.isCancelled, let remaining = self?.remainingTime, remaining > 0 {
        do {
          try await time.sleep(remaining)
        } catch {
          return
        }
      }
      guard !Task.isCancelled else { return }
      self?.deactivate()
    }
  }

  private func publishActivity() {
    guard let session else { return }
    let content: LiveActivity.Content =
      if let endsAt = session.endsAt {
        .countdown(min(session.startedAt, endsAt)...endsAt)
      } else {
        .text(L10n.string("Awake"))
      }
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("Keep Awake"),
        systemImage: "cup.and.saucer.fill",
        content: content,
        priority: .standard,
        relevantContexts: [.focus, .development],
        action: LiveActivity.Action(
          title: L10n.string("Off"), commandKey: KeepAwakePlugin.CommandKey.stop)
      )
    )
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("KeepAwakePreferences must always be encodable: \(error)")
    }
  }

  private static func assertionReason(preset: KeepAwakePreset, mode: KeepAwakeMode) -> String {
    "Notch Hub Keep Awake (\(preset.shortLabel), \(mode.title))"
  }

  private static func errorMessage(for error: any Error) -> String {
    if case SleepAssertionError.creationFailed(let code) = error {
      return L10n.format("Could not prevent sleep (error %lld).", code)
    }
    return L10n.format("Could not prevent sleep: %@", error.localizedDescription)
  }

  // MARK: Commands

  private func refreshCommands() {
    var commands: [PluginCommand] = [
      command(
        KeepAwakePlugin.CommandKey.toggle,
        isActive ? L10n.string("Turn Off Keep Awake") : L10n.string("Turn On Keep Awake"),
        ["caffeinate", "sleep", "awake"],
        isActive ? "cup.and.saucer.fill" : "cup.and.saucer"
      ) { $0.toggle() }
    ]

    for preset in KeepAwakePreset.allCases {
      let title =
        preset == .indefinite
        ? L10n.string("Keep Awake Indefinitely")
        : L10n.format("Keep Awake for %@", preset.title)
      commands.append(
        command(
          preset.startCommandKey,
          title,
          ["caffeinate", "sleep", "awake", preset.shortLabel],
          "cup.and.saucer"
        ) { $0.activate(preset: preset) }
      )
    }

    if let session {
      commands.append(
        command(
          KeepAwakePlugin.CommandKey.stop,
          L10n.string("Stop Keep Awake"),
          ["off", "sleep", "cancel"],
          "xmark"
        ) { $0.deactivate() }
      )
      if session.endsAt != nil {
        commands.append(
          command(
            KeepAwakePlugin.CommandKey.extend15Minutes,
            L10n.string("Extend Keep Awake (+15m)"),
            ["more", "time", "awake"],
            "plus.circle"
          ) { $0.extend() }
        )
      }
    }

    context.setCommands(commands)
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (KeepAwakeModel) -> Void
  ) -> PluginCommand {
    PluginCommand(key: key, title: title, keywords: keywords, systemImage: systemImage) {
      [weak self] in
      self.map(action)
    }
  }
}
