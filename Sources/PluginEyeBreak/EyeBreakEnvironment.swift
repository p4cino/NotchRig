import Foundation

/// The environment conditions that pause reminders, derived from observer events.
///
/// This is the one place that turns lock/unlock, sleep/wake and call start/end events into pause
/// reasons, so every reminder in the plugin (eye breaks and movement reminders) pauses on exactly
/// the same conditions. Pure value type with no AppKit, so it compiles and is tested on Linux.
public struct EyeBreakEnvironment: Hashable, Sendable {
  public private(set) var isScreenLocked = false
  public private(set) var isSystemSleeping = false
  public private(set) var isOnCall = false

  public init() {}

  /// Pause reasons that come from the environment (never `.user`).
  public var pauseReasons: Set<EyeBreakPauseReason> {
    var reasons: Set<EyeBreakPauseReason> = []
    if isScreenLocked { reasons.insert(.screenLocked) }
    if isSystemSleeping { reasons.insert(.systemSleep) }
    if isOnCall { reasons.insert(.activeCall) }
    return reasons
  }

  /// What an event did to the pause conditions.
  public enum Change: Hashable, Sendable {
    case paused(EyeBreakPauseReason)
    case resumed(EyeBreakPauseReason)
    case none
  }

  /// Applies `event` and reports the pause reason it started or cleared, if any.
  @discardableResult
  public mutating func apply(_ event: EyeBreakEnvironmentEvent) -> Change {
    switch event {
    case .screenLocked:
      isScreenLocked = true
      return .paused(.screenLocked)
    case .screenUnlocked:
      isScreenLocked = false
      return .resumed(.screenLocked)
    case .systemWillSleep:
      isSystemSleeping = true
      return .paused(.systemSleep)
    case .systemDidWake:
      isSystemSleeping = false
      return .resumed(.systemSleep)
    case .callStarted:
      isOnCall = true
      return .paused(.activeCall)
    case .callEnded:
      isOnCall = false
      return .resumed(.activeCall)
    case .clockChanged:
      return .none
    }
  }
}
