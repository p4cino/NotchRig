import Foundation

/// Universal injectable clock shared across Notch Hub and its plugins.
///
/// Defaults keep call sites concise:
/// - `NotchClock(now: { ... }, sleep: { ... })` for wall-clock polling plugins.
/// - `NotchClock(uptime: { ... }, sleep: { ... })` for monotonic timers and playback.
/// - `NotchClock(now: { ... }, calendar: { ... }, sleep: { ... })` for calendar-aware plugins.
/// - `NotchClock(now: { ... }, uptime: { ... }, sleep: { ... })` for dual wall/monotonic callers.
/// - ``system`` uses `.continuous` (advancing during sleep); ``suspending`` uses `.suspending`
///   and `ProcessInfo.processInfo.systemUptime` (pausing during sleep).
public struct NotchClock: Sendable {
  /// Wall-clock timestamp for display, caching, and scheduling.
  public var now: @MainActor @Sendable () -> Date

  /// Monotonic elapsed seconds, safe to call off `@MainActor` (such as from an event tap).
  public var uptime: @Sendable () -> TimeInterval

  /// Active calendar for day-boundary arithmetic, safe to call off `@MainActor`.
  public var calendar: @Sendable () -> Calendar

  /// Suspends for `seconds` and throws `CancellationError` when the surrounding task is cancelled.
  public var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  public init(
    now: @escaping @MainActor @Sendable () -> Date = { Date() },
    uptime: (@Sendable () -> TimeInterval)? = nil,
    calendar: @escaping @Sendable () -> Calendar = { Calendar.autoupdatingCurrent },
    sleep: @escaping @MainActor @Sendable (TimeInterval) async throws -> Void = {
      try await Task.sleep(for: .seconds($0), clock: .continuous)
    }
  ) {
    self.now = now
    self.uptime = uptime ?? Self.continuousUptime
    self.calendar = calendar
    self.sleep = sleep
  }

  /// Suspends for `duration` using the clock's configured `sleep` closure.
  @MainActor
  public func sleep(for duration: Duration) async throws {
    let components = duration.components
    let seconds =
      Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    try await sleep(seconds)
  }

  /// Continuous wall and monotonic clock (keeps advancing while the system sleeps).
  public static let system: NotchClock = {
    let origin = ContinuousClock.now
    return NotchClock(
      now: { Date() },
      uptime: { Self.elapsedSeconds(since: origin) },
      calendar: { Calendar.autoupdatingCurrent },
      sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
    )
  }()

  /// Suspending clock (pauses while the system sleeps, matching `ProcessInfo.systemUptime`).
  public static let suspending = NotchClock(
    now: { Date() },
    uptime: { ProcessInfo.processInfo.systemUptime },
    calendar: { Calendar.autoupdatingCurrent },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .suspending) }
  )

  /// Continuous clock whose sleeps carry a tolerance computed from each requested interval.
  public static func system(
    tolerance: @escaping @Sendable (TimeInterval) -> Duration
  ) -> NotchClock {
    let origin = ContinuousClock.now
    return NotchClock(
      now: { Date() },
      uptime: { Self.elapsedSeconds(since: origin) },
      calendar: { Calendar.autoupdatingCurrent },
      sleep: {
        try await Task.sleep(for: .seconds($0), tolerance: tolerance($0), clock: .continuous)
      }
    )
  }

  private static let processOrigin = ContinuousClock.now

  private static func continuousUptime() -> TimeInterval {
    elapsedSeconds(since: processOrigin)
  }

  private static func elapsedSeconds(since origin: ContinuousClock.Instant) -> TimeInterval {
    let elapsed = origin.duration(to: ContinuousClock.now)
    return Double(elapsed.components.seconds)
      + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000
  }
}
