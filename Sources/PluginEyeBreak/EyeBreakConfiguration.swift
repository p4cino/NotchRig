import Foundation

/// Persisted settings for the 20-20-20 Eye Break plugin.
public struct EyeBreakConfiguration: Codable, Hashable, Sendable {
  public static let workIntervalRange = 1...120
  public static let breakDurationRange = 5...120
  public static let snoozeMinutesRange = 1...15

  public var workIntervalMinutes: Int {
    didSet { workIntervalMinutes = Self.clamp(workIntervalMinutes, to: Self.workIntervalRange) }
  }

  public var breakDurationSeconds: Int {
    didSet { breakDurationSeconds = Self.clamp(breakDurationSeconds, to: Self.breakDurationRange) }
  }

  public var snoozeMinutes: Int {
    didSet { snoozeMinutes = Self.clamp(snoozeMinutes, to: Self.snoozeMinutesRange) }
  }

  public init(
    workIntervalMinutes: Int = 20,
    breakDurationSeconds: Int = 20,
    snoozeMinutes: Int = 5
  ) {
    self.workIntervalMinutes = Self.clamp(workIntervalMinutes, to: Self.workIntervalRange)
    self.breakDurationSeconds = Self.clamp(breakDurationSeconds, to: Self.breakDurationRange)
    self.snoozeMinutes = Self.clamp(snoozeMinutes, to: Self.snoozeMinutesRange)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let work = try container.decodeIfPresent(Int.self, forKey: .workIntervalMinutes) ?? 20
    let breakSeconds = try container.decodeIfPresent(Int.self, forKey: .breakDurationSeconds) ?? 20
    let snooze = try container.decodeIfPresent(Int.self, forKey: .snoozeMinutes) ?? 5
    self.init(
      workIntervalMinutes: work,
      breakDurationSeconds: breakSeconds,
      snoozeMinutes: snooze
    )
  }

  public static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
  }
}
