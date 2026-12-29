import Foundation

/// Reasons the 20-20-20 reminder countdown may be paused simultaneously.
public enum EyeBreakPauseReason: String, Hashable, Sendable, CaseIterable {
  case user
  case screenLocked
  case systemSleep
  case activeCall

  public var label: String {
    switch self {
    case .user: L10n.string("Paused")
    case .screenLocked: L10n.string("Screen locked")
    case .systemSleep: L10n.string("Mac sleeping")
    case .activeCall: L10n.string("On a call")
    }
  }
}

/// Current state of the 20-20-20 reminder timer.
public enum EyeBreakState: Hashable, Sendable {
  case idle
  case working(startedAt: Date, nextBreakAt: Date)
  case paused(remainingWork: TimeInterval, reasons: Set<EyeBreakPauseReason>)
  case breakDue(startedAt: Date, endsAt: Date)

  public var isBreakDue: Bool {
    if case .breakDue = self { return true }
    return false
  }

  public var isRunning: Bool {
    switch self {
    case .working, .breakDue: true
    case .idle, .paused: false
    }
  }

  /// Exact date when the single sleeping task should wake, or `nil` when idle/paused.
  public var nextWakeDate: Date? {
    switch self {
    case .working(_, let nextBreakAt): nextBreakAt
    case .breakDue(_, let endsAt): endsAt
    case .idle, .paused: nil
    }
  }
}

/// Result of advancing the scheduler past a deadline.
public enum EyeBreakAdvanceResult: Hashable, Sendable {
  case none
  case breakStarted
  case breakCompleted
}

/// Pure, Linux-testable 20-20-20 reminder scheduler supporting multi-reason pausing, snooze, skip,
/// and deterministic midnight-independent timing.
public struct EyeBreakScheduler: Sendable {
  public private(set) var state: EyeBreakState = .idle
  private var activePauseReasons: Set<EyeBreakPauseReason> = []

  public init() {}

  public mutating func start(at now: Date, configuration: EyeBreakConfiguration) {
    let duration = TimeInterval(configuration.workIntervalMinutes * 60)
    activePauseReasons.remove(.user)
    if activePauseReasons.isEmpty {
      state = .working(startedAt: now, nextBreakAt: now.addingTimeInterval(duration))
    } else {
      state = .paused(remainingWork: duration, reasons: activePauseReasons)
    }
  }

  public mutating func stop() {
    activePauseReasons.remove(.user)
    state = .idle
  }

  public mutating func pause(reason: EyeBreakPauseReason, at now: Date) {
    activePauseReasons.insert(reason)
    switch state {
    case .working(_, let nextBreakAt):
      let remaining = max(1, nextBreakAt.timeIntervalSince(now))
      state = .paused(remainingWork: remaining, reasons: activePauseReasons)
    case .paused(let remaining, _):
      state = .paused(remainingWork: remaining, reasons: activePauseReasons)
    case .breakDue:
      // If screen locks or system sleeps during a break, cancel the active break cleanly and wait
      // paused until the environment resumes.
      if reason == .screenLocked || reason == .systemSleep || reason == .user {
        state = .paused(remainingWork: 0, reasons: activePauseReasons)
      }
    case .idle:
      break
    }
  }

  public mutating func resume(
    reason: EyeBreakPauseReason,
    at now: Date,
    configuration: EyeBreakConfiguration
  ) {
    activePauseReasons.remove(reason)
    guard case .paused(let remaining, _) = state else { return }
    if activePauseReasons.isEmpty {
      let interval =
        remaining > 0 ? remaining : TimeInterval(configuration.workIntervalMinutes * 60)
      state = .working(startedAt: now, nextBreakAt: now.addingTimeInterval(interval))
    } else {
      state = .paused(remainingWork: remaining, reasons: activePauseReasons)
    }
  }

  public mutating func triggerBreakNow(at now: Date, configuration: EyeBreakConfiguration) {
    let duration = TimeInterval(configuration.breakDurationSeconds)
    state = .breakDue(startedAt: now, endsAt: now.addingTimeInterval(duration))
  }

  public mutating func snooze(at now: Date, configuration: EyeBreakConfiguration) {
    guard case .breakDue = state else { return }
    let delay = TimeInterval(configuration.snoozeMinutes * 60)
    if activePauseReasons.isEmpty {
      state = .working(startedAt: now, nextBreakAt: now.addingTimeInterval(delay))
    } else {
      state = .paused(remainingWork: delay, reasons: activePauseReasons)
    }
  }

  public mutating func skipBreak(at now: Date, configuration: EyeBreakConfiguration) {
    guard case .breakDue = state else { return }
    let work = TimeInterval(configuration.workIntervalMinutes * 60)
    if activePauseReasons.isEmpty {
      state = .working(startedAt: now, nextBreakAt: now.addingTimeInterval(work))
    } else {
      state = .paused(remainingWork: work, reasons: activePauseReasons)
    }
  }

  /// Advances state if `now` reached the current deadline.
  public mutating func advance(
    at now: Date,
    configuration: EyeBreakConfiguration
  ) -> EyeBreakAdvanceResult {
    switch state {
    case .working(_, let nextBreakAt) where now >= nextBreakAt:
      let duration = TimeInterval(configuration.breakDurationSeconds)
      state = .breakDue(startedAt: now, endsAt: now.addingTimeInterval(duration))
      return .breakStarted
    case .breakDue(_, let endsAt) where now >= endsAt:
      let work = TimeInterval(configuration.workIntervalMinutes * 60)
      if activePauseReasons.isEmpty {
        state = .working(startedAt: now, nextBreakAt: now.addingTimeInterval(work))
      } else {
        state = .paused(remainingWork: work, reasons: activePauseReasons)
      }
      return .breakCompleted
    default:
      return .none
    }
  }

  public func remainingDuration(at now: Date) -> TimeInterval? {
    switch state {
    case .working(_, let nextBreakAt): max(0, nextBreakAt.timeIntervalSince(now))
    case .breakDue(_, let endsAt): max(0, endsAt.timeIntervalSince(now))
    case .paused(let remaining, _): max(0, remaining)
    case .idle: nil
    }
  }

  public var pauseReasons: Set<EyeBreakPauseReason> {
    activePauseReasons
  }
}
