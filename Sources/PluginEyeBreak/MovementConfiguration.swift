import Foundation

/// What a movement reminder asks the user to do.
public enum MovementKind: String, Codable, CaseIterable, Hashable, Sendable {
  case stand
  case stretch
  case walk
  case water

  public var label: String {
    switch self {
    case .stand: L10n.string("Stand up")
    case .stretch: L10n.string("Stretch")
    case .walk: L10n.string("Walk")
    case .water: L10n.string("Drink water")
    }
  }

  public var systemImage: String {
    switch self {
    case .stand: "figure.stand"
    case .stretch: "figure.flexibility"
    case .walk: "figure.walk"
    case .water: "drop.fill"
    }
  }
}

/// Optional working hours: reminders are only delivered inside this window, on these weekdays.
///
/// The window is a same-day, half-open range `[startMinute, endMinute)` in the local time zone;
/// overnight windows are not supported. `weekdays` uses `Calendar` numbering (1 = Sunday).
public struct MovementWorkingHours: Codable, Hashable, Sendable {
  public static let minimumLengthMinutes = 15
  public static let minutesPerDay = 24 * 60
  public static let defaultWeekdays: Set<Int> = [2, 3, 4, 5, 6]

  public var isEnabled: Bool
  public var startMinute: Int
  public var endMinute: Int
  public var weekdays: Set<Int>

  public init(
    isEnabled: Bool = false,
    startMinute: Int = 9 * 60,
    endMinute: Int = 17 * 60,
    weekdays: Set<Int> = MovementWorkingHours.defaultWeekdays
  ) {
    self.isEnabled = isEnabled
    self.startMinute = startMinute
    self.endMinute = endMinute
    self.weekdays = weekdays
    normalize()
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      isEnabled: try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
      startMinute: try container.decodeIfPresent(Int.self, forKey: .startMinute) ?? 9 * 60,
      endMinute: try container.decodeIfPresent(Int.self, forKey: .endMinute) ?? 17 * 60,
      weekdays: try container.decodeIfPresent(Set<Int>.self, forKey: .weekdays)
        ?? Self.defaultWeekdays
    )
  }

  /// Clamps the window into one day, keeps it at least 15 minutes long and keeps at least one
  /// valid weekday.
  public mutating func normalize() {
    let latestStart = Self.minutesPerDay - Self.minimumLengthMinutes
    startMinute = min(max(startMinute, 0), latestStart)
    endMinute = min(max(endMinute, startMinute + Self.minimumLengthMinutes), Self.minutesPerDay)
    weekdays = weekdays.filter { (1...7).contains($0) }
    if weekdays.isEmpty { weekdays = Self.defaultWeekdays }
  }
}

/// Persisted settings for movement reminders (stand up, stretch, walk, drink water).
public struct MovementConfiguration: Codable, Hashable, Sendable {
  public static let intervalRange = 15...120
  public static let snoozeOptions = [5, 10]
  /// How long a reminder stays on screen if nobody answers it.
  public static let reminderDisplaySeconds: TimeInterval = 120

  public var intervalMinutes: Int {
    didSet { intervalMinutes = Self.clamp(intervalMinutes, to: Self.intervalRange) }
  }

  /// Enabled reminder kinds, rotated in the canonical `MovementKind.allCases` order.
  public var kinds: Set<MovementKind> {
    didSet { if kinds.isEmpty { kinds = Set(MovementKind.allCases) } }
  }

  public var workingHours: MovementWorkingHours {
    didSet { workingHours.normalize() }
  }

  public init(
    intervalMinutes: Int = 45,
    kinds: Set<MovementKind> = Set(MovementKind.allCases),
    workingHours: MovementWorkingHours = MovementWorkingHours()
  ) {
    self.intervalMinutes = Self.clamp(intervalMinutes, to: Self.intervalRange)
    self.kinds = kinds.isEmpty ? Set(MovementKind.allCases) : kinds
    self.workingHours = workingHours
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      intervalMinutes: try container.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? 45,
      kinds: try container.decodeIfPresent(Set<MovementKind>.self, forKey: .kinds)
        ?? Set(MovementKind.allCases),
      workingHours: try container.decodeIfPresent(
        MovementWorkingHours.self, forKey: .workingHours) ?? MovementWorkingHours()
    )
  }

  public var interval: TimeInterval { TimeInterval(intervalMinutes * 60) }

  /// Enabled kinds in canonical order.
  public var orderedKinds: [MovementKind] {
    MovementKind.allCases.filter { kinds.contains($0) }
  }

  public static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
  }
}
