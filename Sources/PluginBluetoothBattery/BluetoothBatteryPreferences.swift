import Foundation

/// User-adjustable behaviour of the Bluetooth battery plugin.
struct BluetoothBatteryPreferences: Hashable, Codable, Sendable {
  static let thresholdRange = 5...50

  /// Percentage at or below which an accessory counts as low.
  var lowBatteryThreshold = 20 {
    didSet { lowBatteryThreshold = Self.clampedThreshold(lowBatteryThreshold) }
  }
  /// A short Live Activity when an accessory connects.
  var showsConnectActivity = true
  /// A Live Activity when an accessory drops below the threshold.
  var showsLowBatteryAlerts = true

  init() {}

  /// Tolerates missing, unknown and out-of-range values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    lowBatteryThreshold = Self.clampedThreshold(
      read(.lowBatteryThreshold, or: defaults.lowBatteryThreshold))
    showsConnectActivity = read(.showsConnectActivity, or: defaults.showsConnectActivity)
    showsLowBatteryAlerts = read(.showsLowBatteryAlerts, or: defaults.showsLowBatteryAlerts)
  }

  private static func clampedThreshold(_ value: Int) -> Int {
    min(max(value, thresholdRange.lowerBound), thresholdRange.upperBound)
  }
}
