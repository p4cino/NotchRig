import Foundation

/// What the user can switch, plus the learned USB baselines.
struct HardwareAlertsPreferences: Hashable, Codable, Sendable {
  static let cooldownRange: ClosedRange<TimeInterval> = 60...86_400

  var checksCharger = true
  var checksUSB = true
  /// Minimum time before the same device or the charger may alert again after a replug.
  var cooldown: TimeInterval = 600 {
    didSet { cooldown = Self.clampedCooldown(cooldown) }
  }
  var baselines = LinkBaselineStore()

  init() {}

  /// Tolerates missing, unknown and out-of-range values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    checksCharger = read(.checksCharger, or: defaults.checksCharger)
    checksUSB = read(.checksUSB, or: defaults.checksUSB)
    cooldown = Self.clampedCooldown(read(.cooldown, or: defaults.cooldown))
    baselines = read(.baselines, or: defaults.baselines)
  }

  var watch: HardwareWatch {
    var watch: HardwareWatch = []
    if checksCharger { watch.insert(.charger) }
    if checksUSB { watch.insert(.usb) }
    return watch
  }

  private static func clampedCooldown(_ value: TimeInterval) -> TimeInterval {
    guard value.isFinite else { return 600 }
    return min(max(value, cooldownRange.lowerBound), cooldownRange.upperBound)
  }
}
