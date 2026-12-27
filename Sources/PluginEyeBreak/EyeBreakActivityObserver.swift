import Foundation

/// Environment signals that pause/resume Eye Break reminders and active Screen Time tracking.
public enum EyeBreakEnvironmentEvent: Hashable, Sendable {
  case screenLocked
  case screenUnlocked
  case systemWillSleep
  case systemDidWake
  case callStarted
  case callEnded
}

/// Clock and calendar abstraction so tests control dates, sleep, and midnight boundaries cleanly.
public struct EyeBreakClock: Sendable {
  public var now: @MainActor @Sendable () -> Date
  public var calendar: @Sendable () -> Calendar
  public var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  public init(
    now: @escaping @MainActor @Sendable () -> Date,
    calendar: @escaping @Sendable () -> Calendar = { Calendar.current },
    sleep: @escaping @MainActor @Sendable (TimeInterval) async throws -> Void
  ) {
    self.now = now
    self.calendar = calendar
    self.sleep = sleep
  }

  public static let system = Self(
    now: { Date() },
    calendar: { Calendar.current },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}

/// Observes screen lock/unlock, system sleep/wake, and active call state without polling.
@MainActor
public protocol EyeBreakActivityObserver: AnyObject {
  func attach(onEvent: @escaping @MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void)
  func detach()
}
