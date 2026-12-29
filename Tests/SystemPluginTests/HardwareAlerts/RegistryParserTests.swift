import Foundation
import Testing

@testable import PluginHardwareAlerts

struct HardwareAlertsRegistryParserTests {
  // MARK: Charger

  /// Shaped like `ioreg -rn AppleSmartBattery` on a MacBook Pro with a 100 W adapter: the battery
  /// supplies 8.228 W and macOS encodes the negative numbers as unsigned 64-bit.
  private var chargerRegistry: [String: Any] {
    [
      "ExternalConnected": true,
      "FullyCharged": false,
      "Voltage": 13040,
      "InstantAmperage": UInt64(18_446_744_073_709_550_985),
      "AdapterDetails": ["Watts": 100, "Current": 5000, "IsWireless": false] as [String: Any],
      "PowerTelemetryData": [
        "BatteryPower": UInt64(18_446_744_073_709_543_388),
        "SystemPowerIn": 80728,
      ] as [String: Any],
    ]
  }

  @Test func parsesAFullChargerRegistry() throws {
    let reading = try #require(ChargerReading(registry: chargerRegistry))
    #expect(reading.isExternalConnected)
    #expect(reading.ratedWatts == 100)
    #expect(try #require(reading.batteryPowerWatts) == -8.228)
    #expect(try #require(reading.systemPowerInWatts) == 80.728)
    #expect(!reading.isFullyCharged)
  }

  @Test func decodesUnsignedSixtyFourBitNegatives() {
    #expect(RegistryValue.integer(UInt64(18_446_744_073_709_543_388)) == -8_228)
    #expect(RegistryValue.integer(NSNumber(value: UInt64(18_446_744_073_709_543_388))) == -8_228)
    #expect(RegistryValue.integer(UInt64.max) == -1)
    #expect(RegistryValue.integer(Int64.min) == Int64.min)
    #expect(RegistryValue.integer(-5) == -5)
    #expect(RegistryValue.integer(NSNumber(value: -5)) == -5)
    #expect(RegistryValue.integer(NSNumber(value: 7)) == 7)
  }

  @Test func readsTheSameNumbersWhenBridgedAsNSNumber() throws {
    var registry = chargerRegistry
    registry["InstantAmperage"] = NSNumber(value: UInt64(18_446_744_073_709_550_985))
    registry["AdapterDetails"] = ["Watts": NSNumber(value: 100)] as [String: Any]
    registry["PowerTelemetryData"] =
      [
        "BatteryPower": NSNumber(value: UInt64(18_446_744_073_709_543_388)),
        "SystemPowerIn": NSNumber(value: 80728),
      ] as [String: Any]
    let reading = try #require(ChargerReading(registry: registry))
    #expect(reading.ratedWatts == 100)
    #expect(try #require(reading.batteryPowerWatts) == -8.228)
  }

  @Test func fallsBackToVoltageTimesAmperageWithoutTelemetry() throws {
    var registry = chargerRegistry
    registry["PowerTelemetryData"] = nil
    let reading = try #require(ChargerReading(registry: registry))
    // 13.04 V * -0.631 A
    #expect(abs(try #require(reading.batteryPowerWatts) - -8.22824) < 0.0001)
    #expect(reading.systemPowerInWatts == nil)
  }

  @Test func fallsBackWhenBatteryPowerHasTheWrongType() throws {
    var registry = chargerRegistry
    registry["PowerTelemetryData"] =
      ["BatteryPower": "n/a", "SystemPowerIn": "n/a"] as [String: Any]
    let reading = try #require(ChargerReading(registry: registry))
    #expect(abs(try #require(reading.batteryPowerWatts) - -8.22824) < 0.0001)
    #expect(reading.systemPowerInWatts == nil)
  }

  @Test func missingConnectionFlagMeansNoReading() {
    var registry = chargerRegistry
    registry["ExternalConnected"] = nil
    #expect(ChargerReading(registry: registry) == nil)
    registry["ExternalConnected"] = "Yes"
    #expect(ChargerReading(registry: registry) == nil)
    #expect(ChargerReading(registry: [:]) == nil)
  }

  @Test func adapterDetailsOfTheWrongShapeLeaveRatedWattsUnknown() throws {
    var registry = chargerRegistry
    registry["AdapterDetails"] = "none"
    #expect(try #require(ChargerReading(registry: registry)).ratedWatts == nil)
    registry["AdapterDetails"] = ["Watts": "100"] as [String: Any]
    #expect(try #require(ChargerReading(registry: registry)).ratedWatts == nil)
    registry["AdapterDetails"] = [:] as [String: Any]
    #expect(try #require(ChargerReading(registry: registry)).ratedWatts == nil)
    registry["AdapterDetails"] = ["Watts": 0] as [String: Any]
    #expect(try #require(ChargerReading(registry: registry)).ratedWatts == 0)
  }

  @Test func disconnectedAdapterHasNoRatingAndNoBatteryFieldsIsTolerated() throws {
    let reading = try #require(ChargerReading(registry: ["ExternalConnected": false]))
    #expect(!reading.isExternalConnected)
    #expect(reading.ratedWatts == nil)
    #expect(reading.batteryPowerWatts == nil)
    #expect(reading.systemPowerInWatts == nil)
    #expect(!reading.isFullyCharged)
  }

  @Test func implausiblePowerReadingsAreDropped() throws {
    var registry = chargerRegistry
    registry["PowerTelemetryData"] =
      ["BatteryPower": 900_000_000, "SystemPowerIn": -5000] as [String: Any]
    registry["InstantAmperage"] = "garbled"
    let reading = try #require(ChargerReading(registry: registry))
    #expect(reading.batteryPowerWatts == nil)
    #expect(reading.systemPowerInWatts == nil)
  }

  @Test func voltageMustBePositiveForTheFallback() throws {
    var registry = chargerRegistry
    registry["PowerTelemetryData"] = nil
    registry["Voltage"] = 0
    #expect(try #require(ChargerReading(registry: registry)).batteryPowerWatts == nil)
  }

  @Test func fullyChargedFlagIsRead() throws {
    var registry = chargerRegistry
    registry["FullyCharged"] = true
    #expect(try #require(ChargerReading(registry: registry)).isFullyCharged)
  }

  // MARK: USB

  private var usbRegistry: [String: Any] {
    [
      "Device Speed": 3,
      "idVendor": 1452,
      "idProduct": 4776,
      "bDeviceClass": 0,
      "USB Product Name": "  Portable SSD  ",
      "USB Vendor Name": "Acme",
      "USB Serial Number": "SECRET-123",
    ]
  }

  @Test func parsesAUSBDevice() throws {
    let link = try #require(USBLink(registry: usbRegistry, entryID: 4_294_970_000))
    #expect(link.entryID == 4_294_970_000)
    #expect(link.vendorID == 1452)
    #expect(link.productID == 4776)
    #expect(link.speed == .superSpeed)
    #expect(link.name == "Portable SSD")
    #expect(!link.isHub)
    #expect(link.modelKey == "1452:4776")
    #expect(!link.modelKey.contains("SECRET"))
  }

  @Test(
    "Every Device Speed from 0 to 5 maps to a speed",
    arguments: [
      (0, USBSpeed.low), (1, .full), (2, .high), (3, .superSpeed), (4, .superSpeedPlus),
      (5, .superSpeedPlusBy2),
    ])
  func knownSpeeds(raw: Int, speed: USBSpeed) throws {
    var registry = usbRegistry
    registry["Device Speed"] = raw
    #expect(try #require(USBLink(registry: registry, entryID: 1)).speed == speed)
  }

  @Test(
    "A Device Speed outside 0...5 is not understood",
    arguments: [-1, 6, 7, 99, Int.max])
  func unknownSpeedsAreIgnored(raw: Int) {
    var registry = usbRegistry
    registry["Device Speed"] = raw
    #expect(USBLink(registry: registry, entryID: 1) == nil)
  }

  @Test func wrongTypesOrMissingKeysMeanNoLink() {
    for key in ["Device Speed", "idVendor", "idProduct"] {
      var missing = usbRegistry
      missing[key] = nil
      #expect(USBLink(registry: missing, entryID: 1) == nil, "missing \(key)")
      var wrong = usbRegistry
      wrong[key] = "3"
      #expect(USBLink(registry: wrong, entryID: 1) == nil, "string for \(key)")
    }
    #expect(USBLink(registry: [:], entryID: 1) == nil)
  }

  @Test func hubsAreRecognizedByDeviceClass() throws {
    var registry = usbRegistry
    registry["bDeviceClass"] = 9
    #expect(try #require(USBLink(registry: registry, entryID: 1)).isHub)
    registry["bDeviceClass"] = NSNumber(value: 9)
    #expect(try #require(USBLink(registry: registry, entryID: 1)).isHub)
    registry["bDeviceClass"] = nil
    #expect(!(try #require(USBLink(registry: registry, entryID: 1)).isHub))
    registry["bDeviceClass"] = "9"
    #expect(!(try #require(USBLink(registry: registry, entryID: 1)).isHub))
  }

  @Test func theNameFallsBackAndNeverComesBackEmpty() throws {
    var registry = usbRegistry
    registry["USB Product Name"] = "   "
    registry["kUSBProductString"] = "Fallback Name"
    #expect(try #require(USBLink(registry: registry, entryID: 1)).name == "Fallback Name")
    registry["kUSBProductString"] = nil
    #expect(try #require(USBLink(registry: registry, entryID: 1)).name == "USB Device")
    registry["USB Product Name"] = 42
    #expect(try #require(USBLink(registry: registry, entryID: 1)).name == "USB Device")
  }

  @Test func idsReadAsNSNumberWork() throws {
    var registry = usbRegistry
    registry["idVendor"] = NSNumber(value: 1452)
    registry["Device Speed"] = NSNumber(value: 4)
    let link = try #require(USBLink(registry: registry, entryID: 1))
    #expect(link.vendorID == 1452)
    #expect(link.speed == .superSpeedPlus)
  }

  @Test func speedLabelsAreReadable() {
    #expect(USBSpeed.high.label == "480 Mb/s")
    #expect(USBSpeed.superSpeed.label == "5 Gb/s")
    #expect(USBSpeed.superSpeedPlus.label == "10 Gb/s")
    #expect(USBSpeed.high < USBSpeed.superSpeed)
  }
}
