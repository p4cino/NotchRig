import Foundation

/// Typed reads from an IORegistry property dictionary (`[String: Any]` as CoreFoundation bridges
/// it). Pure and tolerant: a missing key or a value of the wrong type is `nil`, never a trap.
enum RegistryValue {
  /// Integers come back from IOKit as `NSNumber`. `AppleSmartBattery` stores negative readings as
  /// unsigned 64-bit two's complement (`18446744073709543388` is `-8228`), so every integer is
  /// reinterpreted rather than range-checked.
  static func integer(_ value: Any?) -> Int64? {
    switch value {
    case let value as Int: return Int64(value)
    case let value as Int64: return value
    case let value as Int32: return Int64(value)
    case let value as Int16: return Int64(value)
    case let value as Int8: return Int64(value)
    case let value as UInt64: return Int64(truncatingIfNeeded: value)
    case let value as UInt: return Int64(truncatingIfNeeded: value)
    case let value as UInt32: return Int64(value)
    case let value as UInt16: return Int64(value)
    case let value as UInt8: return Int64(value)
    case let value as NSNumber: return Int64(truncatingIfNeeded: value.uint64Value)
    default: return nil
    }
  }

  static func bool(_ value: Any?) -> Bool? {
    value as? Bool
  }

  static func string(_ value: Any?) -> String? {
    value as? String
  }

  static func dictionary(_ value: Any?) -> [String: Any]? {
    value as? [String: Any]
  }
}

extension ChargerReading {
  /// The largest power the plugin accepts as a measurement; anything beyond is a garbled read.
  static let plausibleWatts = 500.0

  /// Parses the `AppleSmartBattery` registry entry. `nil` when `ExternalConnected` is missing or
  /// not a boolean, because nothing can be said about the charger then.
  init?(registry: [String: Any]) {
    guard let isExternalConnected = RegistryValue.bool(registry["ExternalConnected"]) else {
      return nil
    }
    let adapter = RegistryValue.dictionary(registry["AdapterDetails"])
    let telemetry = RegistryValue.dictionary(registry["PowerTelemetryData"])

    self.init(
      isExternalConnected: isExternalConnected,
      ratedWatts: RegistryValue.integer(adapter?["Watts"]).flatMap { Int(exactly: $0) },
      batteryPowerWatts: Self.batteryPower(registry: registry, telemetry: telemetry),
      systemPowerInWatts: RegistryValue.integer(telemetry?["SystemPowerIn"])
        .flatMap { Self.watts(milliwatts: Double($0)) }
        .flatMap { $0 >= 0 ? $0 : nil },
      isFullyCharged: RegistryValue.bool(registry["FullyCharged"]) ?? false
    )
  }

  /// `PowerTelemetryData.BatteryPower` (mW) when present, else `Voltage` (mV) times
  /// `InstantAmperage` (mA). Negative while the battery supplies power.
  private static func batteryPower(
    registry: [String: Any], telemetry: [String: Any]?
  ) -> Double? {
    if let milliwatts = RegistryValue.integer(telemetry?["BatteryPower"]),
      let watts = watts(milliwatts: Double(milliwatts))
    {
      return watts
    }
    guard let millivolts = RegistryValue.integer(registry["Voltage"]), millivolts > 0,
      let milliamps = RegistryValue.integer(registry["InstantAmperage"])
    else {
      return nil
    }
    return watts(milliwatts: Double(millivolts) * Double(milliamps) / 1_000)
  }

  private static func watts(milliwatts: Double) -> Double? {
    let watts = milliwatts / 1_000
    guard watts.isFinite, abs(watts) < plausibleWatts else { return nil }
    return watts
  }
}

extension USBLink {
  /// Parses an `IOUSBHostDevice` registry entry. `nil` when the vendor, product or a known
  /// `Device Speed` (0...5) is missing; a device the plugin cannot judge is simply not judged.
  init?(registry: [String: Any], entryID: UInt64) {
    guard let rawSpeed = RegistryValue.integer(registry["Device Speed"]),
      let speed = Int(exactly: rawSpeed).flatMap(USBSpeed.init(rawValue:)),
      let vendorID = RegistryValue.integer(registry["idVendor"]).flatMap({ Int(exactly: $0) }),
      let productID = RegistryValue.integer(registry["idProduct"]).flatMap({ Int(exactly: $0) })
    else {
      return nil
    }
    let name = [registry["USB Product Name"], registry["kUSBProductString"]]
      .lazy
      .compactMap { RegistryValue.string($0)?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty }

    self.init(
      entryID: entryID,
      vendorID: vendorID,
      productID: productID,
      name: name ?? L10n.string("USB Device"),
      speed: speed,
      isHub: RegistryValue.integer(registry["bDeviceClass"]) == 9
    )
  }
}

extension USBSpeed {
  /// Short label such as `480 Mb/s` or `10 Gb/s`.
  var label: String {
    switch self {
    case .low: "1.5 Mb/s"
    case .full: "12 Mb/s"
    case .high: "480 Mb/s"
    case .superSpeed: "5 Gb/s"
    case .superSpeedPlus: "10 Gb/s"
    case .superSpeedPlusBy2: "20 Gb/s"
    }
  }
}
