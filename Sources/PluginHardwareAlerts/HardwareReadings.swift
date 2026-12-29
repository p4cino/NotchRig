/// Negotiated USB speed as the registry reports it in `Device Speed` (see `USB.h`,
/// `kUSBDeviceSpeed*`). Values outside 0...5 are not understood and ignored.
enum USBSpeed: Int, Comparable, Hashable, Codable, Sendable {
  case low = 0
  case full = 1
  case high = 2
  case superSpeed = 3
  case superSpeedPlus = 4
  case superSpeedPlusBy2 = 5

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

  var megabitsPerSecond: Int {
    switch self {
    case .low: 2
    case .full: 12
    case .high: 480
    case .superSpeed: 5_000
    case .superSpeedPlus: 10_000
    case .superSpeedPlusBy2: 20_000
    }
  }
}

/// One `IOUSBHostDevice` as the registry describes it.
struct USBLink: Hashable, Sendable {
  /// `IORegistryEntryGetRegistryEntryID`, stable for one connection and readable even while the
  /// device is terminating.
  var entryID: UInt64
  var vendorID: Int
  var productID: Int
  var name: String
  var speed: USBSpeed
  /// `bDeviceClass == 9`. Hubs are never judged: a USB 3 hub enumerates as two devices.
  var isHub: Bool

  /// What a baseline is keyed by: the model, not the unit (no serial number is stored).
  var modelKey: String { "\(vendorID):\(productID)" }
}

/// The charging-related fields of the `AppleSmartBattery` registry entry.
struct ChargerReading: Hashable, Sendable {
  var isExternalConnected: Bool
  /// `AdapterDetails.Watts`. `nil` or 0 while the adapter has not finished negotiating.
  var ratedWatts: Int?
  /// Signed: negative while the battery supplies power. From `PowerTelemetryData.BatteryPower`
  /// (mW), falling back to `Voltage * InstantAmperage`.
  var batteryPowerWatts: Double?
  /// `PowerTelemetryData.SystemPowerIn` in watts, when present.
  var systemPowerInWatts: Double?
  var isFullyCharged: Bool
}

/// What an event source reports. Everything is a plain value so scripted sequences can drive tests.
enum HardwareEvent: Hashable, Sendable {
  /// A power source changed (adapter plugged, unplugged, charging state, capacity step). The
  /// model reads the charger itself.
  case powerSourceChanged
  /// A USB device that was already attached when observation began. Only learns baselines.
  case usbPresent(USBLink)
  case usbArrived(USBLink)
  case usbRemoved(entryID: UInt64)
  /// The Mac woke from sleep. Every `IOUSBHostDevice` re-enumerates, so arrivals are judged only
  /// after a quiet window instead of at their first, lower link speed.
  case woke
}

/// Which observations the user left on.
struct HardwareWatch: OptionSet, Sendable {
  let rawValue: Int
  static let charger = HardwareWatch(rawValue: 1 << 0)
  static let usb = HardwareWatch(rawValue: 1 << 1)
}
