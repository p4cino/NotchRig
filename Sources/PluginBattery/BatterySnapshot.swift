import Foundation

/// Source supplying power to the Mac.
enum PowerSourceKind: String, Hashable, Codable, Sendable {
  case battery
  case acPower
  case ups
  case unknown

  var displayTitle: String {
    switch self {
    case .battery: L10n.string("Battery")
    case .acPower: L10n.string("AC Power")
    case .ups: L10n.string("UPS")
    case .unknown: L10n.string("Unknown")
    }
  }
}

/// High-level charging state derived from IOKit power source fields.
enum BatteryChargeState: String, Hashable, Codable, Sendable {
  case charging
  case charged
  case onBattery
  case pluggedInNotCharging
  case noBattery
}

/// Unparsed fields extracted from a single IOKit power source description dictionary.
struct RawPowerSource: Hashable, Sendable {
  var type: String?
  var powerSourceState: String?
  var currentCapacity: Int?
  var maxCapacity: Int?
  var isCharging: Bool?
  var isCharged: Bool?
  var timeToEmptyMinutes: Int?
  var timeToFullChargeMinutes: Int?

  init(
    type: String? = nil,
    powerSourceState: String? = nil,
    currentCapacity: Int? = nil,
    maxCapacity: Int? = nil,
    isCharging: Bool? = nil,
    isCharged: Bool? = nil,
    timeToEmptyMinutes: Int? = nil,
    timeToFullChargeMinutes: Int? = nil
  ) {
    self.type = type
    self.powerSourceState = powerSourceState
    self.currentCapacity = currentCapacity
    self.maxCapacity = maxCapacity
    self.isCharging = isCharging
    self.isCharged = isCharged
    self.timeToEmptyMinutes = timeToEmptyMinutes
    self.timeToFullChargeMinutes = timeToFullChargeMinutes
  }
}

/// Immutable reading of battery and power state.
struct BatterySnapshot: Hashable, Sendable {
  static let noBattery = BatterySnapshot(
    hasBattery: false,
    percentage: nil,
    powerSource: .acPower,
    chargeState: .noBattery,
    isLowPowerMode: false,
    timeRemainingMinutes: nil,
    watts: nil
  )

  var hasBattery: Bool
  var percentage: Int?
  var powerSource: PowerSourceKind
  var chargeState: BatteryChargeState
  var isLowPowerMode: Bool
  var timeRemainingMinutes: Int?
  var watts: Double?

  var isCharging: Bool { chargeState == .charging }

  var isCriticalBattery: Bool {
    hasBattery && chargeState == .onBattery && (percentage ?? 100) <= 10
  }

  func isLowBattery(threshold: Int) -> Bool {
    hasBattery && chargeState == .onBattery && (percentage ?? 100) <= threshold
  }

  var systemImage: String {
    switch chargeState {
    case .noBattery:
      "powerplug.fill"
    case .charging:
      "battery.100percent.bolt"
    case .charged:
      "battery.100percent"
    case .onBattery, .pluggedInNotCharging:
      Self.batterySymbol(for: percentage ?? 100)
    }
  }

  var statusTitle: String {
    switch chargeState {
    case .charging: L10n.string("Charging")
    case .charged: L10n.string("Charged")
    case .onBattery: L10n.string("On Battery")
    case .pluggedInNotCharging: L10n.string("Plugged In · On Hold")
    case .noBattery: L10n.string("AC Power")
    }
  }

  var formattedTimeRemaining: String? {
    guard let minutes = timeRemainingMinutes, minutes >= 0 else { return nil }
    if minutes == 0 { return "<1m" }
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    let remainingMinutes = minutes % 60
    if remainingMinutes == 0 { return "\(hours)h" }
    return "\(hours)h \(remainingMinutes)m"
  }

  /// Parses raw IOKit power source entries into a normalized `BatterySnapshot`.
  static func parse(
    sources: [RawPowerSource],
    isLowPowerMode: Bool,
    fallbackTimeRemainingSeconds: Double? = nil,
    watts: Double? = nil
  ) -> BatterySnapshot {
    let candidates = sources.filter { $0.currentCapacity != nil && $0.maxCapacity != nil }
    guard
      let source = candidates.first(where: { $0.type == "InternalBattery" }) ?? candidates.first,
      let current = source.currentCapacity,
      let maxCap = source.maxCapacity
    else {
      return BatterySnapshot(
        hasBattery: false,
        percentage: nil,
        powerSource: .acPower,
        chargeState: .noBattery,
        isLowPowerMode: isLowPowerMode,
        timeRemainingMinutes: nil,
        watts: nil
      )
    }

    let percentage: Int =
      if maxCap > 0 {
        {
          let ratio = Double(current) / Double(maxCap) * 100.0
          return ratio.isFinite ? Int(min(100.0, max(0.0, ratio)).rounded()) : 0
        }()
      } else {
        0
      }

    let powerSource = parsePowerSource(state: source.powerSourceState, type: source.type)
    let chargeState: BatteryChargeState =
      if source.isCharging == true {
        .charging
      } else if powerSource == .acPower {
        (source.isCharged == true || percentage == 100) ? .charged : .pluggedInNotCharging
      } else {
        .onBattery
      }

    var timeRemainingMinutes: Int? =
      switch chargeState {
      case .charging:
        source.timeToFullChargeMinutes.flatMap { $0 >= 0 ? $0 : nil }
      case .onBattery:
        source.timeToEmptyMinutes.flatMap { $0 >= 0 ? $0 : nil }
      case .charged, .pluggedInNotCharging, .noBattery:
        nil
      }

    // IOPSGetTimeRemainingEstimate reports time until empty, not time to full charge.
    if timeRemainingMinutes == nil,
      chargeState == .onBattery,
      let fallback = fallbackTimeRemainingSeconds,
      fallback.isFinite,
      fallback >= 0
    {
      let minutes = (fallback / 60.0).rounded()
      if minutes.isFinite, minutes <= Double(Int32.max) {
        timeRemainingMinutes = Int(minutes)
      }
    }

    let sanitizedWatts: Double? = watts.flatMap { value in
      guard value.isFinite else { return nil }
      return value == 0 ? 0.0 : value
    }

    return BatterySnapshot(
      hasBattery: true,
      percentage: percentage,
      powerSource: powerSource,
      chargeState: chargeState,
      isLowPowerMode: isLowPowerMode,
      timeRemainingMinutes: timeRemainingMinutes,
      watts: sanitizedWatts
    )
  }

  private static func parsePowerSource(state: String?, type: String?) -> PowerSourceKind {
    switch state {
    case "AC Power": .acPower
    case "Battery Power": .battery
    case "UPS Power": .ups
    default: type == "UPS" ? .ups : .unknown
    }
  }

  private static func batterySymbol(for percentage: Int) -> String {
    switch percentage {
    case ...10: "battery.0percent"
    case ...35: "battery.25percent"
    case ...60: "battery.50percent"
    case ...85: "battery.75percent"
    default: "battery.100percent"
    }
  }
}
