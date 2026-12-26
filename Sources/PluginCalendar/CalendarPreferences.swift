import Foundation

/// User-adjustable behaviour of the calendar.
struct CalendarPreferences: Hashable, Codable, Sendable {
  enum Layout: String, CaseIterable, Codable, Sendable {
    case day
    case week
  }

  static let leadMinutesRange = 1...60

  /// How long before its start a meeting appears in the notch.
  var leadMinutes = 10 {
    didSet { leadMinutes = Self.clampedLead(leadMinutes) }
  }
  /// Hidden rather than visible calendars, so a newly added calendar shows up by itself.
  var hiddenCalendarIDs: Set<CalendarInfo.ID> = []
  var layout = Layout.day

  var leadTime: TimeInterval { TimeInterval(leadMinutes * 60) }

  init() {}

  /// Tolerates missing, unknown and out-of-range values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    leadMinutes = Self.clampedLead(read(.leadMinutes, or: defaults.leadMinutes))
    hiddenCalendarIDs = read(.hiddenCalendarIDs, or: defaults.hiddenCalendarIDs)
    layout = read(.layout, or: defaults.layout)
  }

  private static func clampedLead(_ minutes: Int) -> Int {
    min(max(minutes, leadMinutesRange.lowerBound), leadMinutesRange.upperBound)
  }
}
