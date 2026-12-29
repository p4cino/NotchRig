import Foundation

/// Seconds spent in calls on one calendar day.
struct MeetingDayTotal: Equatable, Sendable {
  /// Start of the day in the calendar used to build it.
  var day: Date
  var seconds: TimeInterval

  var minutes: Int { Int((seconds / 60).rounded()) }
}

/// Seconds in calls per calendar day for the last seven days, and nothing finer.
///
/// There is no app, no start time and no device here by design: the ledger cannot tell what the
/// user did, only how long calls took each day. It lives in memory; the model writes it to the
/// preferences only when the user opted in.
struct MeetingMinutesLedger: Equatable, Sendable {
  static let windowDays = 7
  /// The longest span that is recorded in one piece. A longer one is clamped to the last
  /// `windowDays` days, so a stuck device cannot book more time than the window holds.
  static let longestSpan: TimeInterval = TimeInterval(windowDays) * 86_400

  /// Seconds by day key (`2026-12-28`, in the user's calendar). Plain strings keep it codable.
  private(set) var secondsByDay: [String: Int]

  init(secondsByDay: [String: Int] = [:]) {
    self.secondsByDay = secondsByDay
  }

  /// Adds `start...end` to the days it touches, splitting at midnight.
  mutating func record(from start: Date, to end: Date, calendar: Calendar) {
    guard end > start else { return }
    var cursor = max(start, end.addingTimeInterval(-Self.longestSpan))
    var guardCount = 0
    while cursor < end, guardCount < Self.windowDays + 2 {
      guardCount += 1
      let dayStart = calendar.startOfDay(for: cursor)
      guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart), nextDay > cursor
      else { return }
      let segmentEnd = min(end, nextDay)
      let key = Self.key(for: dayStart, calendar: calendar)
      secondsByDay[key, default: 0] += Int(segmentEnd.timeIntervalSince(cursor).rounded())
      cursor = segmentEnd
    }
  }

  /// Drops every day that is outside the window ending today, and anything malformed.
  mutating func prune(now: Date, calendar: Calendar) {
    let keep = Set(Self.windowKeys(endingAt: now, calendar: calendar))
    secondsByDay = secondsByDay.filter { keep.contains($0.key) && $0.value > 0 }
  }

  /// The seven days ending today, oldest first. Days without a call are present with zero.
  func days(endingAt now: Date, calendar: Calendar) -> [MeetingDayTotal] {
    let today = calendar.startOfDay(for: now)
    return (0..<Self.windowDays).reversed().compactMap { offset in
      guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
      let seconds = secondsByDay[Self.key(for: day, calendar: calendar)] ?? 0
      return MeetingDayTotal(day: day, seconds: TimeInterval(seconds))
    }
  }

  func totalMinutes(endingAt now: Date, calendar: Calendar) -> Int {
    let seconds = days(endingAt: now, calendar: calendar).reduce(0) { $0 + $1.seconds }
    return Int((seconds / 60).rounded())
  }

  /// A ledger read back from preferences: only well-formed keys inside the window survive, and a
  /// day cannot hold more than 24 hours.
  static func restored(
    from stored: [String: Int], now: Date, calendar: Calendar
  ) -> Self {
    var ledger = Self()
    let keep = Set(windowKeys(endingAt: now, calendar: calendar))
    for (key, seconds) in stored where keep.contains(key) && seconds > 0 {
      ledger.secondsByDay[key] = min(seconds, 86_400)
    }
    return ledger
  }

  static func key(for date: Date, calendar: Calendar) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    let year = parts.year ?? 0
    let month = parts.month ?? 0
    let day = parts.day ?? 0
    return String(format: "%04d-%02d-%02d", year, month, day)
  }

  private static func windowKeys(endingAt now: Date, calendar: Calendar) -> [String] {
    let today = calendar.startOfDay(for: now)
    return (0..<windowDays).compactMap { offset in
      calendar.date(byAdding: .day, value: -offset, to: today).map {
        key(for: $0, calendar: calendar)
      }
    }
  }
}

/// How the plugin words durations and states. Pure, so the tab and the Live Activity agree.
enum MeetingStatusFormatting {
  /// `45 min`, `1 h 05 min`, `2 h`; under half a minute is `0 min`.
  static func duration(minutes: Int) -> String {
    let minutes = max(0, minutes)
    guard minutes >= 60 else { return L10n.format("%lld min", minutes) }
    let hours = minutes / 60
    let rest = minutes % 60
    return rest == 0
      ? L10n.format("%lld h", hours) : L10n.format("%lld h %02lld min", hours, rest)
  }

  /// The title of the Live Activity: generic, or naming the app that holds the microphone.
  static func activityTitle(appName: String?) -> String {
    guard let appName, !appName.isEmpty else { return L10n.string("In a call") }
    return L10n.format("In a call · %@", appName)
  }

  /// What the tab says is in use, without claiming more than the system told.
  static func sourceSummary(_ snapshot: MeetingSignalSnapshot) -> String {
    switch (snapshot.isMicrophoneInUse, snapshot.isCameraInUse) {
    case (true, true): L10n.string("Microphone and camera in use")
    case (true, false): L10n.string("Microphone in use")
    case (false, true): L10n.string("Camera in use")
    case (false, false): L10n.string("Microphone and camera idle")
    }
  }
}
