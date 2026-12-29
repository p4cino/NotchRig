import Foundation
import NotchPluginSDK

/// Environment signals that pause/resume Eye Break reminders and active Screen Time tracking.
public enum EyeBreakEnvironmentEvent: Hashable, Sendable {
  case screenLocked
  case screenUnlocked
  case systemWillSleep
  case systemDidWake
  case callStarted
  case callEnded
  /// The wall clock or the time zone changed (set by the user, NTP, travel or DST handling).
  case clockChanged
}

/// Clock and calendar abstraction so tests control dates, sleep, and midnight boundaries cleanly.
public typealias EyeBreakClock = NotchClock

/// Observes screen lock/unlock, system sleep/wake, and active call state without polling.
@MainActor
public protocol EyeBreakActivityObserver: AnyObject {
  func attach(onEvent: @escaping @MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void)
  func detach()
}
