import Foundation

/// Decides when an accessory has dropped below the threshold, once per crossing.
///
/// An accessory is flagged when its level reaches the threshold and stays flagged until it climbs
/// `hysteresis` points above it, so a level that wobbles around the threshold alerts once. The flag
/// outlives disconnects: Bluetooth accessories flap, and a mouse that reconnects at 15% was already
/// announced. The flags live in memory, so a device that is already low alerts once after each
/// launch or re-enable. Only flagged addresses are stored.
struct LowBatteryTracker: Sendable {
  static let hysteresis = 5

  private(set) var flagged: Set<String> = []

  /// Returns `true` only for the reading that crosses the threshold downwards.
  mutating func update(address: String, percent: Int, threshold: Int) -> Bool {
    if flagged.contains(address) {
      if percent >= threshold + Self.hysteresis {
        flagged.remove(address)
      }
      return false
    }
    guard percent <= threshold else { return false }
    flagged.insert(address)
    return true
  }

  /// Takes back a crossing that could not be shown, so the next reading reports it again.
  mutating func unflag(_ address: String) {
    flagged.remove(address)
  }
}

/// How long to wait between battery reads while at least one accessory is connected.
///
/// A device usually attaches its HID service a moment after the Bluetooth connection, so the first
/// reads come quickly. After that the value is read every five minutes: the level moves by about a
/// point per hours of use, no public API announces a change, and an alert that is five minutes late
/// costs nothing. Nothing is scheduled while nothing is connected.
enum BatteryPollSchedule {
  static let steadyInterval: TimeInterval = 300

  /// The wait after `readCount` reads have completed (at least 1).
  static func delay(afterRead readCount: Int) -> TimeInterval {
    switch readCount {
    case ..<2: 3
    case 2: 15
    case 3: 60
    default: steadyInterval
    }
  }
}

/// One battery-bearing IORegistry entry, reduced to the two values the plugin needs.
struct RegistryBatteryEntry: Hashable, Sendable {
  var address: String?
  var percent: Int?
}

enum RegistryBatteryParser {
  /// Maps entries to levels by normalized address. Entries without a valid address or a level of
  /// 1 to 100 are dropped: a 0 means the device does not know, since an empty accessory is off and
  /// therefore not connected. When an address has several entries, the lowest wins, so a stale
  /// high value never hides a low battery.
  static func levels(from entries: [RegistryBatteryEntry]) -> [String: Int] {
    var result: [String: Int] = [:]
    for entry in entries {
      guard let raw = entry.address, let address = BluetoothAddress.normalize(raw),
        let percent = entry.percent, (1...100).contains(percent)
      else { continue }
      result[address] = min(result[address] ?? percent, percent)
    }
    return result
  }
}
