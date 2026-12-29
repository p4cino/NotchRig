import Foundation

/// User-adjustable behaviour of the battery plugin.
struct BatteryPreferences: Hashable, Codable, Sendable {
  /// When the battery Live Activity is published in the notch.
  enum ActivityVisibility: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
    case always
    case whenChargingOrLow
    case never

    var id: Self { self }

    var title: String {
      switch self {
      case .always: L10n.string("Always")
      case .whenChargingOrLow: L10n.string("Charging or Low")
      case .never: L10n.string("Never")
      }
    }
  }

  static let thresholdRange = 5...50

  var visibility: ActivityVisibility = .always

  /// Percentage at or below which battery status is treated as low while discharging.
  var lowBatteryThreshold = 20 {
    didSet { lowBatteryThreshold = Self.clampedThreshold(lowBatteryThreshold) }
  }

  init() {}

  /// Tolerates missing, unknown and out-of-range values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    visibility = read(.visibility, or: defaults.visibility)
    lowBatteryThreshold = Self.clampedThreshold(
      read(.lowBatteryThreshold, or: defaults.lowBatteryThreshold))
  }

  private static func clampedThreshold(_ value: Int) -> Int {
    min(max(value, thresholdRange.lowerBound), thresholdRange.upperBound)
  }
}
