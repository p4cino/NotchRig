import Foundation

enum AlertKind: String, Hashable, Sendable {
  case charger
  case usb
}

/// What an alert is about, stable across replugs: the adapter, or a USB device model.
struct AlertKey: Hashable, Sendable {
  var kind: AlertKind
  var subject: String

  static let charger = Self(kind: .charger, subject: "adapter")

  static func usb(model: String) -> Self {
    Self(kind: .usb, subject: model)
  }
}

struct HardwareAlert: Hashable, Identifiable, Sendable {
  var key: AlertKey
  /// The connection it was raised for: the registry entry ID of a USB device, or the adapter's
  /// connection counter.
  var connection: UInt64
  var raisedAt: Date
  /// Short, for the pill: a device name or "Charger".
  var title: String
  /// Shorter still: `USB 480 Mb/s`, `30 W charger`.
  var pillText: String
  /// The full sentence for the expanded view and the Command Palette.
  var message: String
  /// SF Symbol name.
  var systemImage: String
  /// For USB alerts, the speed the device linked at; dismissing makes it the new baseline.
  var usbSpeed: USBSpeed?

  var id: AlertKey { key }
}

/// Decides which alerts are shown: dedupe per connection, a cooldown against flapping cables,
/// and dismissal. Pure state with an injected `now`.
///
/// A connection is one span of a device being attached (arrival to removal) or of an adapter
/// being plugged in. Alerts are per key (kind and subject), so replugging the same device is the
/// same subject on a new connection.
struct AlertCenter: Sendable {
  enum Outcome: Hashable, Sendable {
    case shown
    /// The key is already showing an alert on this connection.
    case alreadyActive
    /// The user dismissed it on this connection.
    case dismissed
    /// The key alerted less than a cooldown ago.
    case coolingDown
  }

  var cooldown: TimeInterval
  /// In the order they were raised.
  private(set) var active: [HardwareAlert] = []
  private var dismissed: [AlertKey: UInt64] = [:]
  private var lastRaised: [AlertKey: Date] = [:]
  /// How many raises the cooldown swallowed.
  private(set) var suppressedCount = 0

  init(cooldown: TimeInterval) {
    self.cooldown = cooldown
  }

  /// What `raise` would do, without doing it.
  func outcome(for key: AlertKey, connection: UInt64, now: Date) -> Outcome {
    if active.contains(where: { $0.key == key }) {
      return .alreadyActive
    }
    if dismissed[key] == connection {
      return .dismissed
    }
    if let last = lastRaised[key] {
      let elapsed = now.timeIntervalSince(last)
      // A negative interval means the wall clock moved back; do not stay silent for hours.
      if elapsed >= 0, elapsed < cooldown {
        return .coolingDown
      }
    }
    return .shown
  }

  @discardableResult
  mutating func raise(_ alert: HardwareAlert) -> Outcome {
    let outcome = outcome(for: alert.key, connection: alert.connection, now: alert.raisedAt)
    switch outcome {
    case .shown:
      pruneExpired(now: alert.raisedAt)
      active.append(alert)
      lastRaised[alert.key] = alert.raisedAt
    case .coolingDown:
      suppressedCount += 1
    case .alreadyActive, .dismissed:
      break
    }
    return outcome
  }

  /// The device was removed or the adapter unplugged: its alert and its dismissal end with it.
  mutating func connectionEnded(kind: AlertKind, connection: UInt64) {
    active.removeAll { $0.key.kind == kind && $0.connection == connection }
    dismissed = dismissed.filter { $0.key.kind != kind || $0.value != connection }
  }

  /// The condition behind an alert went away while the connection stays. The cooldown and any
  /// dismissal remain, so the same condition returning does not alert again at once.
  @discardableResult
  mutating func resolve(_ key: AlertKey) -> Bool {
    guard let index = active.firstIndex(where: { $0.key == key }) else { return false }
    active.remove(at: index)
    return true
  }

  /// Ends everything of one kind, as when the user switches that check off.
  mutating func clear(kind: AlertKind) {
    active.removeAll { $0.key.kind == kind }
    dismissed = dismissed.filter { $0.key.kind != kind }
  }

  /// Removes the alert and ignores the key for the rest of its connection. Returns what was
  /// removed.
  @discardableResult
  mutating func dismiss(_ key: AlertKey) -> HardwareAlert? {
    guard let index = active.firstIndex(where: { $0.key == key }) else { return nil }
    let alert = active.remove(at: index)
    dismissed[key] = alert.connection
    return alert
  }

  @discardableResult
  mutating func dismissAll() -> [HardwareAlert] {
    active.map(\.key).compactMap { dismiss($0) }
  }

  /// Keeps `lastRaised` bounded by the keys that can still suppress something.
  private mutating func pruneExpired(now: Date) {
    lastRaised = lastRaised.filter { _, last in
      let elapsed = now.timeIntervalSince(last)
      return elapsed >= 0 && elapsed < cooldown
    }
  }
}
