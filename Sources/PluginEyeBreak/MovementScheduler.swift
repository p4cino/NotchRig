import Foundation

/// Current state of the movement reminder schedule.
public enum MovementState: Hashable, Sendable {
  case idle
  /// Armed: the next reminder is due at `nextAt` (already moved inside the working hours).
  case waiting(nextAt: Date)
  /// A reminder is on screen until `dismissAt`.
  case due(prompt: MovementPrompt, shownAt: Date, dismissAt: Date)
  /// Held by one or more reasons; `remaining` is what is left of the interval.
  case paused(remaining: TimeInterval, reasons: Set<EyeBreakPauseReason>)

  public var isDue: Bool {
    if case .due = self { return true }
    return false
  }

  public var isRunning: Bool {
    switch self {
    case .waiting, .due: true
    case .idle, .paused: false
    }
  }

  /// The one date the sleeping task should wake at, or `nil` when idle or paused.
  public var nextWakeDate: Date? {
    switch self {
    case .waiting(let nextAt): nextAt
    case .due(_, _, let dismissAt): dismissAt
    case .idle, .paused: nil
    }
  }
}

/// Result of advancing the scheduler past a deadline.
public enum MovementAdvanceResult: Hashable, Sendable {
  case none
  case reminderDue
  /// Nobody answered; the reminder went away by itself and the next one is armed.
  case reminderExpired
}

/// Pure, Linux-testable schedule for movement reminders.
///
/// It holds no timers: it computes dates, and the model sleeps until `state.nextWakeDate`.
/// Pausing is driven by one set of reasons (`setPauseReasons`) built from `EyeBreakEnvironment`
/// plus the user's own pause, the same reasons Eye Break uses.
public struct MovementScheduler: Sendable {
  /// A lock or sleep at least this long counts as having moved: the interval starts afresh.
  public static let awayResetThreshold: TimeInterval = 10 * 60
  /// A reminder that was pending when a pause began is shown no sooner than this after resuming.
  public static let postPauseGrace: TimeInterval = 60

  public private(set) var state: MovementState = .idle
  public private(set) var pauseReasons: Set<EyeBreakPauseReason> = []
  private var rotation = MovementRotation()
  private var pauseEpisode: PauseEpisode?

  private struct PauseEpisode: Sendable {
    let since: Date
    var wasAway: Bool
  }

  public init() {}

  // MARK: Lifecycle

  public mutating func start(
    at now: Date,
    configuration: MovementConfiguration,
    calendar: Calendar
  ) {
    if pauseReasons.isEmpty {
      pauseEpisode = nil
      state = .waiting(
        nextAt: fit(now.addingTimeInterval(configuration.interval), configuration, calendar))
    } else {
      beginPause(at: now, remaining: configuration.interval)
    }
  }

  /// Back to idle. The recorded pause reasons stay, because the environment does not reset.
  public mutating func stop() {
    pauseEpisode = nil
    state = .idle
  }

  // MARK: Pausing

  /// Reconciles the schedule with the full set of reasons that currently hold reminders back.
  public mutating func setPauseReasons(
    _ reasons: Set<EyeBreakPauseReason>,
    at now: Date,
    configuration: MovementConfiguration,
    calendar: Calendar
  ) {
    pauseReasons = reasons
    switch state {
    case .idle:
      return
    case .waiting(let nextAt):
      guard !reasons.isEmpty else { return }
      // An armed date that waits for tomorrow's window can be far away; never keep more than
      // one interval, so the paused countdown stays meaningful.
      let remaining = min(max(1, nextAt.timeIntervalSince(now)), configuration.interval)
      beginPause(at: now, remaining: remaining)
    case .due:
      // The shown reminder is withdrawn; it comes back shortly after the pause ends.
      guard !reasons.isEmpty else { return }
      beginPause(at: now, remaining: Self.postPauseGrace)
    case .paused(let remaining, _):
      if reasons.isEmpty {
        resume(at: now, remaining: remaining, configuration: configuration, calendar: calendar)
      } else {
        if var episode = pauseEpisode {
          episode.wasAway = episode.wasAway || Self.isAway(reasons)
          pauseEpisode = episode
        }
        state = .paused(remaining: remaining, reasons: reasons)
      }
    }
  }

  // MARK: Reminders

  /// Shows a reminder now. Only from `.waiting`: a paused schedule stays paused.
  @discardableResult
  public mutating func remindNow(at now: Date, configuration: MovementConfiguration) -> Bool {
    guard case .waiting = state else { return false }
    showReminder(at: now, configuration: configuration)
    return true
  }

  /// The user did it: arm the next reminder one full interval away.
  @discardableResult
  public mutating func done(
    at now: Date,
    configuration: MovementConfiguration,
    calendar: Calendar
  ) -> Bool {
    guard case .due = state else { return false }
    state = .waiting(
      nextAt: fit(now.addingTimeInterval(configuration.interval), configuration, calendar))
    return true
  }

  /// Delays a reminder that is due by 5 or 10 minutes. Anything else is refused.
  @discardableResult
  public mutating func snooze(
    minutes: Int,
    at now: Date,
    configuration: MovementConfiguration,
    calendar: Calendar
  ) -> Bool {
    guard case .due = state, MovementConfiguration.snoozeOptions.contains(minutes) else {
      return false
    }
    state = .waiting(
      nextAt: fit(now.addingTimeInterval(TimeInterval(minutes * 60)), configuration, calendar))
    return true
  }

  /// Advances the state if `now` reached the current deadline.
  public mutating func advance(
    at now: Date,
    configuration: MovementConfiguration,
    calendar: Calendar
  ) -> MovementAdvanceResult {
    switch state {
    case .waiting(let nextAt) where now >= nextAt:
      guard
        MovementSchedule.isWithinWorkingHours(
          now, hours: configuration.workingHours, calendar: calendar)
      else {
        // A time zone or settings change moved the window while the task slept.
        state = .waiting(nextAt: fit(now, configuration, calendar))
        return .none
      }
      showReminder(at: now, configuration: configuration)
      return .reminderDue
    case .due(_, _, let dismissAt) where now >= dismissAt:
      state = .waiting(
        nextAt: fit(now.addingTimeInterval(configuration.interval), configuration, calendar))
      return .reminderExpired
    default:
      return .none
    }
  }

  // MARK: Reconfiguration

  /// Re-fits the armed date after the clock, the time zone or the working hours changed.
  public mutating func refit(configuration: MovementConfiguration, calendar: Calendar) {
    guard case .waiting(let nextAt) = state else { return }
    state = .waiting(nextAt: fit(nextAt, configuration, calendar))
  }

  /// Restarts the countdown after the interval setting changed.
  public mutating func restart(
    at now: Date,
    configuration: MovementConfiguration,
    calendar: Calendar
  ) {
    switch state {
    case .waiting:
      state = .waiting(
        nextAt: fit(now.addingTimeInterval(configuration.interval), configuration, calendar))
    case .paused(_, let reasons):
      state = .paused(remaining: configuration.interval, reasons: reasons)
    case .idle, .due:
      break
    }
  }

  // MARK: Helpers

  private mutating func showReminder(at now: Date, configuration: MovementConfiguration) {
    let prompt = rotation.next(kinds: configuration.orderedKinds)
    state = .due(
      prompt: prompt,
      shownAt: now,
      dismissAt: now.addingTimeInterval(MovementConfiguration.reminderDisplaySeconds)
    )
  }

  private mutating func beginPause(at now: Date, remaining: TimeInterval) {
    pauseEpisode = PauseEpisode(since: now, wasAway: Self.isAway(pauseReasons))
    state = .paused(remaining: remaining, reasons: pauseReasons)
  }

  private mutating func resume(
    at now: Date,
    remaining: TimeInterval,
    configuration: MovementConfiguration,
    calendar: Calendar
  ) {
    let episode = pauseEpisode
    pauseEpisode = nil
    let wasAwayLong =
      (episode?.wasAway ?? false)
      && now.timeIntervalSince(episode?.since ?? now) >= Self.awayResetThreshold
    let delay = wasAwayLong ? configuration.interval : max(remaining, Self.postPauseGrace)
    state = .waiting(nextAt: fit(now.addingTimeInterval(delay), configuration, calendar))
  }

  private func fit(
    _ candidate: Date,
    _ configuration: MovementConfiguration,
    _ calendar: Calendar
  ) -> Date {
    MovementSchedule.nextReminder(
      candidate: candidate,
      interval: configuration.interval,
      hours: configuration.workingHours,
      calendar: calendar
    )
  }

  private static func isAway(_ reasons: Set<EyeBreakPauseReason>) -> Bool {
    reasons.contains(.screenLocked) || reasons.contains(.systemSleep)
  }
}
