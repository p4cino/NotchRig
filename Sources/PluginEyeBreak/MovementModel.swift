import Foundation
import NotchPluginSDK
import Observation

/// Coordinates movement reminders (stand up, stretch, walk, drink water): the pure scheduler, the
/// shared pause conditions, one sleeping task and the reminder Live Activity.
///
/// Guarantees:
/// - Nothing runs until the user starts the reminders: no task, no activity, no observer.
/// - Zero polling: exactly one sleeping task, armed for the next deadline, and only while the
///   schedule is `.waiting` or a reminder is `.due`. Paused, idle and stopped hold no task.
/// - The Live Activity exists only while a reminder is on screen, and ends by itself.
/// - Nothing is recorded: no history of reminders, answers or screen time is kept anywhere.
/// - `stop()` synchronously cancels the task, withdraws the commands and ends the Live Activity.
@Observable
@MainActor
public final class MovementModel {
  static let configurationKey = "movementConfiguration"
  static let activityKey = "movement"

  public var configuration: MovementConfiguration {
    didSet {
      guard configuration != oldValue else { return }
      saveConfiguration()
      applyConfigurationChange(from: oldValue)
    }
  }

  public private(set) var state: MovementState = .idle
  public private(set) var activePauseReasons: Set<EyeBreakPauseReason> = []
  /// Whether the user paused the reminders by hand (as opposed to lock, sleep or a call).
  public private(set) var isUserPaused = false

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let clock: EyeBreakClock
  @ObservationIgnored private let commandSink: BreakCommandSink
  @ObservationIgnored private var scheduler = MovementScheduler()
  @ObservationIgnored private var environment: EyeBreakEnvironment
  @ObservationIgnored private var driverTask: Task<Void, Never>?
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    clock: EyeBreakClock,
    environment: EyeBreakEnvironment = EyeBreakEnvironment(),
    commandSink: BreakCommandSink? = nil
  ) {
    self.context = context
    self.clock = clock
    self.environment = environment
    self.commandSink = commandSink ?? { [context] in context.setCommands($0) }
    var loaded =
      context.preference(MovementConfiguration.self, forKey: Self.configurationKey)
      ?? MovementConfiguration()
    loaded.workingHours.normalize()
    self.configuration = loaded
    scheduler.setPauseReasons(
      environment.pauseReasons, at: clock.now(), configuration: loaded, calendar: clock.calendar())
    activePauseReasons = environment.pauseReasons
    refreshCommands()
  }

  // MARK: User actions

  public func startReminders() {
    guard canAct, state == .idle else { return }
    isUserPaused = false
    scheduler.setPauseReasons(
      currentPauseReasons, at: clock.now(), configuration: configuration,
      calendar: clock.calendar())
    scheduler.start(at: clock.now(), configuration: configuration, calendar: clock.calendar())
    syncState()
  }

  public func pauseReminders() {
    guard canAct, state.isRunning else { return }
    isUserPaused = true
    reconcilePauseReasons()
  }

  public func resumeReminders() {
    guard canAct, isUserPaused else { return }
    isUserPaused = false
    reconcilePauseReasons()
  }

  public func stopReminders() {
    guard canAct else { return }
    isUserPaused = false
    scheduler.stop()
    syncState()
  }

  /// "Done": the user moved. The next reminder is one full interval away.
  public func markDone() {
    guard canAct else { return }
    if scheduler.done(at: clock.now(), configuration: configuration, calendar: clock.calendar()) {
      syncState()
    }
  }

  /// Snoozes the reminder on screen by 5 or 10 minutes; other values are ignored.
  public func snooze(minutes: Int) {
    guard canAct else { return }
    if scheduler.snooze(
      minutes: minutes, at: clock.now(), configuration: configuration, calendar: clock.calendar())
    {
      syncState()
    }
  }

  /// Shows a reminder now instead of waiting. Does nothing while paused or stopped.
  public func remindNow() {
    guard canAct else { return }
    if scheduler.remindNow(at: clock.now(), configuration: configuration) {
      syncState()
    }
  }

  // MARK: Environment

  public func handleEnvironmentEvent(_ event: EyeBreakEnvironmentEvent) {
    guard canAct else { return }
    environment.apply(event)
    if event == .clockChanged {
      // The wall clock or the time zone moved: the armed date may now be outside the working
      // hours, and the sleeping task was sized by the old clock.
      scheduler.refit(configuration: configuration, calendar: clock.calendar())
      syncState()
    } else {
      reconcilePauseReasons()
    }
  }

  public func stop() {
    isStopped = true
    driverTask?.cancel()
    driverTask = nil
    scheduler.stop()
    state = .idle
    context.endActivity(key: Self.activityKey)
    commandSink([])
  }

  // MARK: Private

  private var canAct: Bool { !isStopped && context.isActive }

  private var currentPauseReasons: Set<EyeBreakPauseReason> {
    var reasons = environment.pauseReasons
    if isUserPaused { reasons.insert(.user) }
    return reasons
  }

  private func reconcilePauseReasons() {
    scheduler.setPauseReasons(
      currentPauseReasons, at: clock.now(), configuration: configuration,
      calendar: clock.calendar())
    syncState()
  }

  private func applyConfigurationChange(from old: MovementConfiguration) {
    guard canAct else { return }
    if configuration.intervalMinutes != old.intervalMinutes {
      scheduler.restart(
        at: clock.now(), configuration: configuration, calendar: clock.calendar())
    } else if configuration.workingHours != old.workingHours {
      scheduler.refit(configuration: configuration, calendar: clock.calendar())
    }
    syncState()
  }

  private func syncState() {
    state = scheduler.state
    activePauseReasons = scheduler.pauseReasons

    if case .due(let prompt, _, _) = state {
      context.publish(
        LiveActivity(
          key: Self.activityKey,
          title: prompt.text,
          systemImage: prompt.systemImage,
          content: .text(prompt.text),
          priority: .standard,
          // A Live Activity carries one action: Done is the pill button. Snooze 5 and 10 minutes
          // are in the expanded view and the Command Palette.
          action: LiveActivity.Action(title: L10n.string("Done"), commandKey: "movement.done")
        )
      )
    } else {
      context.endActivity(key: Self.activityKey)
    }

    refreshCommands()
    rescheduleDriver()
  }

  private func rescheduleDriver() {
    driverTask?.cancel()
    driverTask = nil

    guard canAct, state.isRunning else { return }
    driverTask = context.run { [weak self, clock] in
      while !Task.isCancelled {
        guard let self, self.canAct else { return }
        guard let wakeDate = self.scheduler.state.nextWakeDate else { return }
        let remaining = wakeDate.timeIntervalSince(clock.now())
        if remaining > 0 {
          do {
            try await clock.sleep(remaining)
          } catch {
            return
          }
          guard !Task.isCancelled, self.canAct else { return }
        }
        let result = self.scheduler.advance(
          at: clock.now(), configuration: self.configuration, calendar: clock.calendar())
        if result != .none || self.scheduler.state.nextWakeDate != wakeDate {
          self.syncState()
          return
        }
      }
    }
  }

  private func refreshCommands() {
    var commands: [PluginCommand] = []
    switch state {
    case .idle:
      commands.append(
        command(
          "movement.start", L10n.string("Start Movement Reminders"), ["move", "stand", "water"],
          "figure.walk"
        ) {
          $0.startReminders()
        })
    case .waiting:
      commands.append(
        command(
          "movement.now", L10n.string("Remind Me to Move Now"), ["move", "stretch", "now"],
          "figure.walk"
        ) {
          $0.remindNow()
        })
      commands.append(
        command(
          "movement.pause", L10n.string("Pause Movement Reminders"), ["move", "pause"], "pause"
        ) {
          $0.pauseReminders()
        })
      commands.append(
        command("movement.stop", L10n.string("Stop Movement Reminders"), ["move", "stop"], "xmark")
        {
          $0.stopReminders()
        })
    case .paused:
      if isUserPaused {
        commands.append(
          command(
            "movement.resume", L10n.string("Resume Movement Reminders"), ["move", "play"], "play"
          ) {
            $0.resumeReminders()
          })
      }
      commands.append(
        command("movement.stop", L10n.string("Stop Movement Reminders"), ["move", "stop"], "xmark")
        {
          $0.stopReminders()
        })
    case .due:
      commands.append(
        command(
          "movement.done", L10n.string("Movement Done"), ["move", "done", "dismiss"], "checkmark"
        ) {
          $0.markDone()
        })
      for minutes in MovementConfiguration.snoozeOptions {
        commands.append(
          command(
            "movement.snooze.\(minutes)",
            L10n.format("Snooze Movement Reminder %lld min", minutes),
            ["move", "later", "snooze"], "clock"
          ) { $0.snooze(minutes: minutes) })
      }
    }
    commandSink(commands)
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (MovementModel) -> Void
  ) -> PluginCommand {
    PluginCommand(key: key, title: title, keywords: keywords, systemImage: systemImage) {
      [weak self] in
      self.map(action)
    }
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // Settings view can emit one final update during teardown.
    } catch {
      assertionFailure("MovementConfiguration must be encodable: \(error)")
    }
  }
}
