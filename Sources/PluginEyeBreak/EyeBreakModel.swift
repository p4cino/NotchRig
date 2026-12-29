import Foundation
import NotchPluginSDK
import Observation

/// Coordinates the 20-20-20 Eye Break scheduler, daily Screen Time summary, environment observer,
/// single sleeping task, and break-due Live Activity.
///
/// Guarantees:
/// - Zero idle polling: a sleeping task exists ONLY while the timer is actively counting down
///   (`.working` or `.breakDue`), never when idle, paused, or stopped.
/// - Live Activity is published ONLY while a break is due/active.
/// - `stop()` synchronously cancels the task, detaches the observer, clears commands, and ends the
///   Live Activity.
@Observable
@MainActor
public final class EyeBreakModel {
  static let configurationKey = "configuration"
  static let activityKey = "eye-break"

  public var configuration: EyeBreakConfiguration {
    didSet {
      if configuration != oldValue {
        saveConfiguration()
      }
    }
  }

  public private(set) var state: EyeBreakState = .idle
  public private(set) var screenTime: ScreenTimeSummary
  public private(set) var activePauseReasons: Set<EyeBreakPauseReason> = []

  public var isScreenTimePaused: Bool {
    environment.isScreenLocked || environment.isSystemSleeping
  }

  /// Lock, sleep and call state, shared with the movement reminders of the same plugin.
  public private(set) var environment = EyeBreakEnvironment()

  /// Called with every environment event after Eye Break has handled it, so the movement
  /// reminders pause on exactly the same conditions without a second observer.
  @ObservationIgnored var environmentSink: (@MainActor (EyeBreakEnvironmentEvent) -> Void)?

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let observer: any EyeBreakActivityObserver
  @ObservationIgnored private let clock: EyeBreakClock
  @ObservationIgnored private var scheduler = EyeBreakScheduler()
  @ObservationIgnored private var driverTask: Task<Void, Never>?
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private let commandSink: BreakCommandSink

  init(
    context: PluginContext,
    observer: any EyeBreakActivityObserver,
    clock: EyeBreakClock,
    commandSink: BreakCommandSink? = nil
  ) {
    self.context = context
    self.commandSink = commandSink ?? { [context] in context.setCommands($0) }
    self.observer = observer
    self.clock = clock
    self.configuration =
      context.preference(EyeBreakConfiguration.self, forKey: Self.configurationKey)
      ?? EyeBreakConfiguration()
    self.screenTime = ScreenTimeSummary(
      at: clock.now(),
      calendar: clock.calendar(),
      startsActive: true
    )
    observer.attach { [weak self] event in
      self?.handleEnvironmentEvent(event)
    }
    refreshCommands()
  }

  public func startTimer() {
    guard !isStopped, context.isActive else { return }
    scheduler.start(at: clock.now(), configuration: configuration)
    syncState()
  }

  public func pauseTimer() {
    guard !isStopped, context.isActive else { return }
    scheduler.pause(reason: .user, at: clock.now())
    syncState()
  }

  public func resumeTimer() {
    guard !isStopped, context.isActive else { return }
    scheduler.resume(reason: .user, at: clock.now(), configuration: configuration)
    syncState()
  }

  public func resetTimer() {
    guard !isStopped, context.isActive else { return }
    scheduler.stop()
    syncState()
  }

  public func takeBreakNow() {
    guard !isStopped, context.isActive else { return }
    scheduler.triggerBreakNow(at: clock.now(), configuration: configuration)
    syncState()
  }

  public func snoozeBreak() {
    guard !isStopped, context.isActive else { return }
    scheduler.snooze(at: clock.now(), configuration: configuration)
    syncState()
  }

  public func skipBreak() {
    guard !isStopped, context.isActive else { return }
    let now = clock.now()
    if state.isBreakDue {
      screenTime.recordSkippedBreak(at: now, calendar: clock.calendar())
    }
    scheduler.skipBreak(at: now, configuration: configuration)
    syncState()
  }

  /// Today's completed break count (rolls over cleanly at midnight).
  public func completedBreaksToday(at now: Date? = nil) -> Int {
    screenTime.completedBreaksToday(at: now ?? clock.now(), calendar: clock.calendar())
  }

  /// Today's skipped break count (rolls over cleanly at midnight).
  public func skippedBreaksToday(at now: Date? = nil) -> Int {
    screenTime.skippedBreaksToday(at: now ?? clock.now(), calendar: clock.calendar())
  }

  /// Active screen time accrued today (excluding locked/sleep intervals).
  public func activeScreenTimeToday(at now: Date? = nil) -> TimeInterval {
    let reference = now ?? clock.now()
    return screenTime.activeSeconds(at: reference, calendar: clock.calendar())
  }

  public func handleEnvironmentEvent(_ event: EyeBreakEnvironmentEvent) {
    guard !isStopped, context.isActive else { return }
    let now = clock.now()
    let calendar = clock.calendar()

    let change = environment.apply(event)
    switch event {
    case .screenLocked, .systemWillSleep:
      screenTime.endActiveSegment(at: now, calendar: calendar)
    case .screenUnlocked, .systemDidWake:
      if !environment.isScreenLocked && !environment.isSystemSleeping {
        screenTime.beginActiveSegment(at: now, calendar: calendar)
      }
    case .callStarted, .callEnded, .clockChanged:
      break
    }

    switch change {
    case .paused(let reason):
      scheduler.pause(reason: reason, at: now)
    case .resumed(let reason):
      scheduler.resume(reason: reason, at: now, configuration: configuration)
    case .none:
      break
    }

    syncState()
    environmentSink?(event)
  }

  public func stop() {
    isStopped = true
    driverTask?.cancel()
    driverTask = nil
    observer.detach()
    scheduler.stop()
    state = .idle
    context.endActivity(key: Self.activityKey)
    commandSink([])
    environmentSink = nil
  }

  private func syncState() {
    state = scheduler.state
    activePauseReasons = scheduler.pauseReasons

    if case .breakDue(let startedAt, let endsAt) = state {
      context.publish(
        LiveActivity(
          key: Self.activityKey,
          title: L10n.string("Eye Break"),
          systemImage: "eye",
          content: .countdown(startedAt...endsAt),
          priority: .timeSensitive,
          // LiveActivity supports a single action; Skip is the pill action, and both Snooze and
          // Skip appear in the expanded view and Command Palette.
          action: LiveActivity.Action(title: L10n.string("Skip"), commandKey: "eye-break.skip")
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

    guard !isStopped, context.isActive, state.isRunning else { return }
    driverTask = context.run { [weak self, clock] in
      while !Task.isCancelled {
        guard let self, !self.isStopped, self.context.isActive else { return }
        guard let wakeDate = self.scheduler.state.nextWakeDate else { return }
        let now = clock.now()
        let remaining = wakeDate.timeIntervalSince(now)
        if remaining > 0 {
          do {
            try await clock.sleep(remaining)
          } catch {
            return
          }
          guard !Task.isCancelled, !self.isStopped, self.context.isActive else { return }
        }
        let checkTime = clock.now()
        let result = self.scheduler.advance(at: checkTime, configuration: self.configuration)
        if result == .breakCompleted {
          self.screenTime.recordCompletedBreak(at: checkTime, calendar: clock.calendar())
        }
        if result != .none {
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
          "eye-break.start", L10n.string("Start Eye Break Timer"), ["20-20-20", "eye", "break"],
          "eye"
        ) {
          $0.startTimer()
        })
      commands.append(
        command("eye-break.now", L10n.string("Take Eye Break Now"), ["eye", "rest"], "eyes") {
          $0.takeBreakNow()
        })
    case .working:
      commands.append(
        command("eye-break.pause", L10n.string("Pause Eye Break Timer"), ["eye", "pause"], "pause")
        {
          $0.pauseTimer()
        })
      commands.append(
        command("eye-break.now", L10n.string("Take Eye Break Now"), ["eye", "rest"], "eyes") {
          $0.takeBreakNow()
        })
      commands.append(
        command("eye-break.reset", L10n.string("Stop Eye Break Timer"), ["eye", "stop"], "xmark") {
          $0.resetTimer()
        })
    case .paused(_, let reasons):
      if reasons.contains(.user) {
        commands.append(
          command(
            "eye-break.resume", L10n.string("Resume Eye Break Timer"), ["eye", "play"], "play"
          ) {
            $0.resumeTimer()
          })
      }
      commands.append(
        command("eye-break.now", L10n.string("Take Eye Break Now"), ["eye", "rest"], "eyes") {
          $0.takeBreakNow()
        })
      commands.append(
        command("eye-break.reset", L10n.string("Stop Eye Break Timer"), ["eye", "stop"], "xmark") {
          $0.resetTimer()
        })
    case .breakDue:
      commands.append(
        command(
          "eye-break.snooze", L10n.string("Snooze Eye Break"), ["eye", "later", "snooze"], "clock"
        ) {
          $0.snoozeBreak()
        })
      commands.append(
        command(
          "eye-break.skip", L10n.string("Skip Eye Break"), ["eye", "skip", "dismiss"], "forward.end"
        ) {
          $0.skipBreak()
        })
    }
    commandSink(commands)
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (EyeBreakModel) -> Void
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
      assertionFailure("EyeBreakConfiguration must be encodable: \(error)")
    }
  }
}
