import Foundation

/// In-memory daily active Screen Time summary that resets cleanly at midnight in the injected
/// `Calendar` (DST-safe) and never credits time while locked or asleep.
public struct ScreenTimeSummary: Sendable {
  public private(set) var dayStart: Date
  public private(set) var accumulatedActiveSeconds: TimeInterval = 0
  public private(set) var completedBreaks = 0
  public private(set) var skippedBreaks = 0
  private var activeSegmentStart: Date?

  public init(at now: Date, calendar: Calendar, startsActive: Bool = true) {
    self.dayStart = calendar.startOfDay(for: now)
    self.activeSegmentStart = startsActive ? now : nil
  }

  /// Accumulates elapsed active time up to `now`, rolling over cleanly at midnight boundaries.
  /// Multi-day gaps after wake are handled by resetting to `startOfDay(for: now)` without crediting
  /// sleep duration (call `endActiveSegment(at:)` on lock/sleep and `beginActiveSegment(at:)` on
  /// unlock/wake).
  public mutating func rolloverIfNeeded(at now: Date, calendar: Calendar) {
    let currentDayStart = calendar.startOfDay(for: now)
    guard currentDayStart > dayStart else { return }

    if activeSegmentStart != nil {
      // Only credit time from today's midnight up to now; discard previous day's totals.
      let todayElapsed = max(0, now.timeIntervalSince(currentDayStart))
      dayStart = currentDayStart
      accumulatedActiveSeconds = todayElapsed
      activeSegmentStart = now
    } else {
      dayStart = currentDayStart
      accumulatedActiveSeconds = 0
    }
    completedBreaks = 0
    skippedBreaks = 0
  }

  public mutating func beginActiveSegment(at now: Date, calendar: Calendar) {
    rolloverIfNeeded(at: now, calendar: calendar)
    if activeSegmentStart == nil {
      activeSegmentStart = now
    }
  }

  public mutating func endActiveSegment(at now: Date, calendar: Calendar) {
    guard let segmentStart = activeSegmentStart else {
      rolloverIfNeeded(at: now, calendar: calendar)
      return
    }
    let currentDayStart = calendar.startOfDay(for: now)
    if currentDayStart > dayStart {
      // Session spanned midnight while actively unlocked; keep only today's portion.
      let todayElapsed = max(0, now.timeIntervalSince(currentDayStart))
      dayStart = currentDayStart
      accumulatedActiveSeconds = todayElapsed
      completedBreaks = 0
      skippedBreaks = 0
    } else {
      accumulatedActiveSeconds += max(0, now.timeIntervalSince(segmentStart))
    }
    activeSegmentStart = nil
  }

  public mutating func recordCompletedBreak(at now: Date, calendar: Calendar) {
    rolloverIfNeeded(at: now, calendar: calendar)
    completedBreaks += 1
  }

  public mutating func recordSkippedBreak(at now: Date, calendar: Calendar) {
    rolloverIfNeeded(at: now, calendar: calendar)
    skippedBreaks += 1
  }

  /// Derives today's active screen time on demand with zero idle timer.
  public func activeSeconds(at now: Date, calendar: Calendar) -> TimeInterval {
    let currentDayStart = calendar.startOfDay(for: now)
    if currentDayStart > dayStart {
      guard activeSegmentStart != nil else { return 0 }
      return max(0, now.timeIntervalSince(currentDayStart))
    }
    guard let segmentStart = activeSegmentStart else {
      return accumulatedActiveSeconds
    }
    return accumulatedActiveSeconds + max(0, now.timeIntervalSince(segmentStart))
  }

  /// Today's completed breaks, automatically returning `0` after midnight without waiting for a
  /// mutating event.
  public func completedBreaksToday(at now: Date, calendar: Calendar) -> Int {
    calendar.startOfDay(for: now) > dayStart ? 0 : completedBreaks
  }

  /// Today's skipped breaks, automatically returning `0` after midnight without waiting for a
  /// mutating event.
  public func skippedBreaksToday(at now: Date, calendar: Calendar) -> Int {
    calendar.startOfDay(for: now) > dayStart ? 0 : skippedBreaks
  }

  /// DST-safe next midnight date for UI/testing inspection.
  public static func nextMidnight(after date: Date, calendar: Calendar) -> Date {
    let startOfToday = calendar.startOfDay(for: date)
    return calendar.date(byAdding: .day, value: 1, to: startOfToday)
      ?? startOfToday.addingTimeInterval(86_400)
  }

  public static func formattedDuration(_ seconds: TimeInterval) -> String {
    let totalMinutes = max(0, Int(seconds / 60))
    let hours = totalMinutes / 60
    let minutes = totalMinutes % 60
    if hours > 0 {
      return "\(hours)h \(minutes)m"
    }
    return "\(minutes)m"
  }
}
