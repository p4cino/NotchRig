import Foundation
import NotchPluginSDK
import Observation

/// State and behaviour of the timers: one focus timer or Pomodoro, plus an independent stopwatch.
@Observable
@MainActor
final class TimersModel {
  enum SessionKind: Hashable, Codable, Sendable {
    case focus
    case pomodoro(PomodoroPhase)
  }

  struct Session: Hashable, Codable, Sendable {
    var kind: SessionKind
    var countdown: Countdown
  }

  static let configurationKey = "configuration"
  static let sessionKey = "activeSession"
  static let stopwatchKey = "activeStopwatch"
  static let completionNoticeDuration: TimeInterval = 8
  /// Expired timers older than this threshold on restore do not emit a stale alert.
  static let staleCompletionThreshold: TimeInterval = 3600

  private(set) var session: Session?
  private(set) var stopwatch: Stopwatch?
  private(set) var notificationStatusMessage: String?
  private(set) var isRequestingNotificationPermission = false
  var configuration: TimersConfiguration {
    didSet {
      if configuration != oldValue {
        saveConfiguration()
      }
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let time: TimeSource
  @ObservationIgnored private let notifier: any TimerNotifier
  /// Waits for the current countdown or completion notice to end. At most one exists.
  @ObservationIgnored private var driver: Task<Void, Never>?
  @ObservationIgnored private var pendingPermissionTask: Task<Void, Never>?

  init(
    context: PluginContext,
    time: TimeSource,
    notifier: any TimerNotifier = NoOpTimerNotifier()
  ) {
    self.context = context
    self.time = time
    self.notifier = notifier
    configuration = context.preference(forKey: Self.configurationKey) ?? TimersConfiguration()
    let now = time.now()
    restoreSession(at: now)
    restoreStopwatch()
    refreshCommands()
  }

  /// Cancels scheduled tasks while leaving persisted active timer state intact for restore.
  func stop() {
    driver?.cancel()
    driver = nil
    pendingPermissionTask?.cancel()
    pendingPermissionTask = nil
    isRequestingNotificationPermission = false
  }

  // MARK: Notification preferences

  /// Updates `notifyOnCompletion`, requesting OS notification permission only when turning it on.
  func setNotifyOnCompletion(_ enabled: Bool) {
    if !enabled {
      pendingPermissionTask?.cancel()
      pendingPermissionTask = nil
      isRequestingNotificationPermission = false
      notificationStatusMessage = nil
      configuration.notifyOnCompletion = false
      return
    }
    guard !configuration.notifyOnCompletion, !isRequestingNotificationPermission else { return }
    notificationStatusMessage = nil
    isRequestingNotificationPermission = true
    pendingPermissionTask = context.run { [weak self] in
      await self?.requestNotificationAuthorization()
    }
  }

  @discardableResult
  func requestNotificationAuthorization() async -> Bool {
    defer {
      isRequestingNotificationPermission = false
      pendingPermissionTask = nil
    }
    do {
      let granted = try await context.requestAccess(to: .notifications) { [notifier] in
        await notifier.requestAuthorization()
      }
      guard !Task.isCancelled else { return false }
      if granted {
        configuration.notifyOnCompletion = true
        notificationStatusMessage = nil
        return true
      } else {
        configuration.notifyOnCompletion = false
        notificationStatusMessage =
          L10n.string(
            "Notifications are unavailable or denied. Enable them in System Settings to receive alerts."
          )
        return false
      }
    } catch PluginContextError.inactive {
      configuration.notifyOnCompletion = false
      notificationStatusMessage = nil
      return false
    } catch {
      configuration.notifyOnCompletion = false
      notificationStatusMessage = L10n.string("Could not enable notifications.")
      return false
    }
  }

  // MARK: Focus timer and Pomodoro

  func startFocus() {
    let duration = TimeInterval(max(1, configuration.focusMinutes) * 60)
    begin(Session(kind: .focus, countdown: Countdown(duration: duration, startingAt: time.now())))
  }

  /// Starts a one-off focus countdown clamped to `TimersConfiguration.minutesRange` without
  /// modifying `configuration.focusMinutes`.
  func startFocus(durationMinutes: Int) {
    let clamped = min(
      max(durationMinutes, TimersConfiguration.minutesRange.lowerBound),
      TimersConfiguration.minutesRange.upperBound
    )
    let duration = TimeInterval(clamped * 60)
    begin(Session(kind: .focus, countdown: Countdown(duration: duration, startingAt: time.now())))
  }

  func startPomodoro() {
    begin(pomodoroSession(.first))
  }

  /// Ends the current Pomodoro phase early without firing completion alerts.
  func skipPhase() {
    guard case .pomodoro(let phase) = session?.kind else { return }
    begin(pomodoroSession(phase.next(configuration)))
  }

  func toggleSessionPause() {
    guard var session else { return }
    if session.countdown.isPaused {
      session.countdown.resume(at: time.now())
    } else {
      session.countdown.pause(at: time.now())
    }
    begin(session)
  }

  func cancelSession() {
    driver?.cancel()
    driver = nil
    let hadSession = session != nil
    session = nil
    if hadSession {
      saveSession(nil)
    }
    context.endActivity(key: ActivityKey.session)
    refreshCommands()
  }

  // MARK: Stopwatch

  func startStopwatch() {
    setStopwatch(Stopwatch(startingAt: time.now()))
  }

  func toggleStopwatchPause() {
    guard var stopwatch else { return }
    if stopwatch.isPaused {
      stopwatch.resume(at: time.now())
    } else {
      stopwatch.pause(at: time.now())
    }
    setStopwatch(stopwatch)
  }

  func recordLap() {
    guard var stopwatch, !stopwatch.isPaused else { return }
    stopwatch.recordLap(at: time.now())
    setStopwatch(stopwatch)
  }

  func resetStopwatch() {
    setStopwatch(nil)
  }

  // MARK: Restoration

  /// Advances an expired running Pomodoro phase modulo one full cycle duration in O(1) time.
  ///
  /// Starting from the phase immediately following `phase` at its original completion boundary,
  /// `overdue` is reduced modulo `PomodoroPhase.cycleDuration(configuration)` and then walked
  /// across at most `2 * roundsBeforeLongBreak` phases to find the exact active phase and
  /// remaining time.
  static func advancedPomodoro(
    from phase: PomodoroPhase,
    overdue: TimeInterval,
    configuration: TimersConfiguration,
    at now: Date
  ) -> Session {
    let maxSteps = max(1, configuration.roundsBeforeLongBreak) * 2
    let cycleDuration = PomodoroPhase.cycleDuration(configuration)
    guard overdue.isFinite, overdue >= 0, cycleDuration.isFinite, cycleDuration > 0 else {
      let next = phase.next(configuration)
      return Session(
        kind: .pomodoro(next),
        countdown: Countdown(duration: next.duration(configuration), startingAt: now)
      )
    }
    var current = phase.next(configuration)
    var offset = overdue.truncatingRemainder(dividingBy: cycleDuration)
    for _ in 0..<maxSteps {
      let duration = current.duration(configuration)
      if offset < duration {
        return Session(
          kind: .pomodoro(current),
          countdown: Countdown(duration: duration, remaining: duration - offset, at: now)
        )
      }
      offset -= duration
      current = current.next(configuration)
    }
    // Floating-point remainder landed on a phase boundary; start the current phase fresh.
    return Session(
      kind: .pomodoro(current),
      countdown: Countdown(duration: current.duration(configuration), startingAt: now)
    )
  }

  private func restoreSession(at now: Date) {
    guard let saved: Session = context.preference(forKey: Self.sessionKey) else { return }
    if saved.countdown.isPaused || saved.countdown.remaining(at: now) > 0 {
      begin(saved, persist: false)
      return
    }
    let overdue: TimeInterval
    if case .running(let endsAt) = saved.countdown.phase {
      overdue = max(0, now.timeIntervalSince(endsAt))
    } else {
      overdue = 0
    }
    switch saved.kind {
    case .focus:
      // Clear persisted state before scheduling async notice dismissal so relaunch cannot repeat it.
      saveSession(nil)
      session = nil
      context.publish(.focusComplete)
      if overdue <= Self.staleCompletionThreshold {
        deliverCompletionAlert(
          title: L10n.string("Focus Complete"), body: L10n.string("Your focus session has ended."))
      }
      armCompletionNoticeDismissal()
    case .pomodoro(let phase):
      let advanced = Self.advancedPomodoro(
        from: phase, overdue: overdue, configuration: configuration, at: now)
      begin(advanced, persist: true)
      if overdue <= Self.staleCompletionThreshold, case .pomodoro(let nextPhase) = advanced.kind {
        let alert = Self.pomodoroAlert(transitioningTo: nextPhase)
        deliverCompletionAlert(title: alert.title, body: alert.body)
      }
    }
  }

  private func restoreStopwatch() {
    guard let saved: Stopwatch = context.preference(forKey: Self.stopwatchKey) else { return }
    stopwatch = saved
    context.publish(saved.liveActivity)
  }

  // MARK: Session driver

  /// Makes `newSession` current and restarts the driver to match it.
  private func begin(_ newSession: Session, persist: Bool = true) {
    driver?.cancel()
    driver = nil
    session = newSession
    if persist {
      saveSession(newSession)
    }
    context.publish(newSession.liveActivity(at: time.now()))
    refreshCommands()
    if !newSession.countdown.isPaused {
      driver = context.run { [weak self, time] in
        // Loops because the system clock may be set back while waiting.
        while !Task.isCancelled, let remaining = self?.remainingTime, remaining > 0 {
          do {
            try await time.sleep(remaining)
          } catch {
            return
          }
        }
        guard !Task.isCancelled else { return }
        await self?.completeCountdown()
      }
    }
  }

  private var remainingTime: TimeInterval? {
    session?.countdown.remaining(at: time.now())
  }

  private func completeCountdown() async {
    switch session?.kind {
    case .pomodoro(let phase):
      let nextPhase = phase.next(configuration)
      begin(pomodoroSession(nextPhase))
      let alert = Self.pomodoroAlert(transitioningTo: nextPhase)
      deliverCompletionAlert(title: alert.title, body: alert.body)
    case .focus:
      await finishFocus()
    case nil:
      break
    }
  }

  private func finishFocus() async {
    session = nil
    saveSession(nil)
    refreshCommands()
    context.publish(.focusComplete)
    deliverCompletionAlert(
      title: L10n.string("Focus Complete"), body: L10n.string("Your focus session has ended."))
    do {
      try await time.sleep(Self.completionNoticeDuration)
    } catch {
      return
    }
    guard !Task.isCancelled else { return }
    driver = nil
    context.endActivity(key: ActivityKey.session)
  }

  private func armCompletionNoticeDismissal() {
    driver?.cancel()
    driver = context.run { [weak self, time] in
      do {
        try await time.sleep(Self.completionNoticeDuration)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.finishNotice()
    }
  }

  private func finishNotice() {
    driver = nil
    context.endActivity(key: ActivityKey.session)
  }

  private func deliverCompletionAlert(title: String, body: String) {
    if configuration.notifyOnCompletion {
      // Through `context.run`, so the host can cancel it: the notifier used to spawn an untracked
      // task that could still post a completion alert after the plugin was disabled.
      context.run { [notifier, configuration] in
        await notifier.notifyCompletion(
          title: title,
          body: body,
          playSound: configuration.playSoundOnCompletion
        )
      }
    } else if configuration.playSoundOnCompletion {
      notifier.playSoundOnly()
    }
  }

  private static func pomodoroAlert(transitioningTo phase: PomodoroPhase) -> (
    title: String, body: String
  ) {
    switch phase {
    case .shortBreak:
      (L10n.string("Focus Complete"), L10n.string("Time for a short break."))
    case .longBreak:
      (L10n.string("Focus Complete"), L10n.string("Time for a long break."))
    case .focus(let round):
      (L10n.string("Break Over"), L10n.format("Starting Pomodoro %lld.", round))
    }
  }

  private func pomodoroSession(_ phase: PomodoroPhase) -> Session {
    let countdown = Countdown(duration: phase.duration(configuration), startingAt: time.now())
    return Session(kind: .pomodoro(phase), countdown: countdown)
  }

  private func setStopwatch(_ newValue: Stopwatch?) {
    let changed = stopwatch != newValue
    stopwatch = newValue
    if changed {
      saveStopwatch(newValue)
    }
    if let newValue {
      context.publish(newValue.liveActivity)
    } else {
      context.endActivity(key: ActivityKey.stopwatch)
    }
    refreshCommands()
  }

  // MARK: Persistence

  private func saveConfiguration() {
    savePreference(configuration, forKey: Self.configurationKey)
  }

  // A cleared slot removes the key instead of storing a JSON `null` that every reader has to treat
  // as absent.
  private func saveSession(_ value: Session?) {
    saveOptionalPreference(value, forKey: Self.sessionKey)
  }

  private func saveStopwatch(_ value: Stopwatch?) {
    saveOptionalPreference(value, forKey: Self.stopwatchKey)
  }

  private func saveOptionalPreference(_ value: (some Encodable)?, forKey key: String) {
    do {
      if let value {
        try context.setPreference(value, forKey: key)
      } else {
        try context.removePreference(forKey: key)
      }
    } catch PluginContextError.inactive {
      // A settings view or teardown call can outlive the plugin by one update; ignore it.
    } catch {
      assertionFailure("Timer preference '\(key)' must always be encodable: \(error)")
    }
  }

  private func savePreference(_ value: some Encodable, forKey key: String) {
    do {
      try context.setPreference(value, forKey: key)
    } catch PluginContextError.inactive {
      // A settings view or teardown call can outlive the plugin by one update; ignore it.
    } catch {
      assertionFailure("Timer preference '\(key)' must always be encodable: \(error)")
    }
  }

  // MARK: Commands

  /// Offers only the actions that make sense in the current state.
  private func refreshCommands() {
    var commands = [
      command(
        TimersPlugin.CommandKey.focusStart, L10n.string("Start Focus Timer"),
        ["countdown", "deep work"], "timer"
      ) {
        $0.startFocus()
      },
      command(
        TimersPlugin.CommandKey.pomodoroStart, L10n.string("Start Pomodoro"), ["focus", "break"],
        "repeat"
      ) {
        $0.startPomodoro()
      },
    ]
    if let session {
      let isPaused = session.countdown.isPaused
      commands.append(
        command(
          "session.toggle",
          isPaused ? L10n.string("Resume Timer") : L10n.string("Pause Timer"),
          ["focus", "pomodoro"],
          isPaused ? "play" : "pause"
        ) { $0.toggleSessionPause() })
      commands.append(
        command(
          "session.cancel", L10n.string("Cancel Timer"), ["stop", "focus", "pomodoro"], "xmark"
        ) {
          $0.cancelSession()
        })
      if case .pomodoro = session.kind {
        commands.append(
          command(
            "pomodoro.skip", L10n.string("Skip Pomodoro Phase"), ["next", "break"], "forward.end"
          ) {
            $0.skipPhase()
          })
      }
    }
    if let stopwatch {
      let isPaused = stopwatch.isPaused
      commands.append(
        command(
          "stopwatch.toggle",
          isPaused ? L10n.string("Resume Stopwatch") : L10n.string("Pause Stopwatch"), [],
          isPaused ? "play" : "pause"
        ) { $0.toggleStopwatchPause() })
      if !isPaused {
        commands.append(
          command("stopwatch.lap", L10n.string("Record Lap"), ["stopwatch", "split"], "flag") {
            $0.recordLap()
          })
      }
      commands.append(
        command(
          "stopwatch.reset", L10n.string("Reset Stopwatch"), ["stop", "clear"],
          "arrow.counterclockwise"
        ) {
          $0.resetStopwatch()
        })
    } else {
      commands.append(
        command("stopwatch.start", L10n.string("Start Stopwatch"), ["elapsed"], "stopwatch") {
          $0.startStopwatch()
        })
    }
    context.setCommands(commands)
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (TimersModel) -> Void
  ) -> PluginCommand {
    PluginCommand(key: key, title: title, keywords: keywords, systemImage: systemImage) {
      [weak self] in
      self.map(action)
    }
  }
}
