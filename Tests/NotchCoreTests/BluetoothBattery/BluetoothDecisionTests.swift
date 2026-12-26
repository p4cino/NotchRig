import Foundation
import Testing

@testable import PluginBluetoothBattery

struct BluetoothDecisionTests {
  // MARK: Classification

  @Test(arguments: [
    (UInt32(4), UInt32(6), "AirPods Pro", PeripheralKind.headphones),
    (4, 1, "Headset", .headphones),
    (4, 0, "Generic Audio", .headphones),
    (4, 5, "Speaker", .speaker),
    (5, 0x10, "Magic Keyboard", .keyboard),
    (5, 0x30, "Combo", .keyboard),
    (5, 0x20, "Magic Mouse", .mouse),
    (5, 0x20, "Magic Trackpad", .trackpad),
    (5, 0x02, "Controller", .gamepad),
  ])
  func classifiesAccessories(
    major: UInt32, minor: UInt32, name: String, expected: PeripheralKind
  ) {
    #expect(PeripheralKind.classify(major: major, minor: minor, name: name) == expected)
  }

  @Test(arguments: [
    (UInt32(1), UInt32(3)),  // computer
    (2, 3),  // phone
    (4, 4),  // microphone only
    (4, 8),  // car audio
    (5, 0x03),  // remote control
    (0, 0),
  ])
  func ignoresDevicesThatAreNotAccessories(major: UInt32, minor: UInt32) {
    #expect(PeripheralKind.classify(major: major, minor: minor, name: "Device") == nil)
  }

  // MARK: Addresses

  @Test func normalizesAddresses() {
    #expect(BluetoothAddress.normalize("AA-BB-CC-DD-EE-01") == "aa-bb-cc-dd-ee-01")
    #expect(BluetoothAddress.normalize("aa:bb:cc:dd:ee:01") == "aa-bb-cc-dd-ee-01")
    #expect(BluetoothAddress.normalize("aabbccddee01") == "aa-bb-cc-dd-ee-01")
    #expect(BluetoothAddress.normalize("aa-bb-cc") == nil)
    #expect(BluetoothAddress.normalize("zz-bb-cc-dd-ee-01") == nil)
    #expect(BluetoothAddress.normalize("") == nil)
  }

  // MARK: Registry parsing

  @Test func registryParserKeepsValidLevelsByNormalizedAddress() {
    let levels = RegistryBatteryParser.levels(from: [
      RegistryBatteryEntry(address: "AA-BB-CC-DD-EE-01", percent: 80),
      RegistryBatteryEntry(address: "aa:bb:cc:dd:ee:02", percent: 100),
      RegistryBatteryEntry(address: "aa-bb-cc-dd-ee-03", percent: 0),
      RegistryBatteryEntry(address: "aa-bb-cc-dd-ee-04", percent: 101),
      RegistryBatteryEntry(address: "aa-bb-cc-dd-ee-05", percent: -4),
      RegistryBatteryEntry(address: "garbage", percent: 50),
      RegistryBatteryEntry(address: nil, percent: 50),
      RegistryBatteryEntry(address: "aa-bb-cc-dd-ee-06", percent: nil),
    ])
    #expect(levels == ["aa-bb-cc-dd-ee-01": 80, "aa-bb-cc-dd-ee-02": 100])
  }

  @Test func registryParserTakesTheLowestOfSeveralEntries() {
    let levels = RegistryBatteryParser.levels(from: [
      RegistryBatteryEntry(address: "aa-bb-cc-dd-ee-01", percent: 90),
      RegistryBatteryEntry(address: "AA:BB:CC:DD:EE:01", percent: 40),
      RegistryBatteryEntry(address: "aa-bb-cc-dd-ee-01", percent: 70),
    ])
    #expect(levels == ["aa-bb-cc-dd-ee-01": 40])
  }

  // MARK: Tracker

  /// `#expect` cannot call a mutating method, so the result is bound first.
  private func crosses(
    _ tracker: inout LowBatteryTracker, _ address: String = "a", _ percent: Int,
    threshold: Int = 20
  ) -> Bool {
    tracker.update(address: address, percent: percent, threshold: threshold)
  }

  @Test func trackerAlertsOnlyWhenCrossingDownwards() {
    var tracker = LowBatteryTracker()
    #expect(!crosses(&tracker, "a", 50))
    #expect(!crosses(&tracker, "a", 21))
    #expect(crosses(&tracker, "a", 20))
    #expect(!crosses(&tracker, "a", 10))
    #expect(!crosses(&tracker, "a", 24))
    #expect(!crosses(&tracker, "a", 20))
    #expect(!crosses(&tracker, "a", 25))
    #expect(tracker.flagged.isEmpty)
    #expect(crosses(&tracker, "a", 19))
  }

  @Test func trackerKeepsDevicesIndependentAndStoresOnlyFlaggedOnes() {
    var tracker = LowBatteryTracker()
    #expect(crosses(&tracker, "a", 5))
    #expect(!crosses(&tracker, "b", 80))
    #expect(crosses(&tracker, "b", 8))
    #expect(tracker.flagged == ["a", "b"])
  }

  // MARK: Schedule

  @Test func scheduleStartsFastAndSettlesAtFiveMinutes() {
    let delays = (1...6).map(BatteryPollSchedule.delay(afterRead:))
    #expect(delays == [3, 15, 60, 300, 300, 300])
    #expect(BatteryPollSchedule.delay(afterRead: 0) == 3)
  }
}
