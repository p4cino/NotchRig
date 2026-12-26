import Foundation
import Testing

@testable import PluginHardwareAlerts

struct HardwareAlertsLinkBaselineStoreTests {
  @Test func newDevicesStartAtTheirFirstSpeed() {
    var store = LinkBaselineStore()
    #expect(store.bestSpeed(for: "1:2") == nil)
    let result1 = store.learn(key: "1:2", name: "SSD", speed: .high)
    #expect(result1)
    #expect(store.bestSpeed(for: "1:2") == .high)
  }

  @Test func theBaselineOnlyRises() {
    var store = LinkBaselineStore()
    store.learn(key: "1:2", name: "SSD", speed: .superSpeedPlus)
    store.learn(key: "1:2", name: "SSD", speed: .high)
    #expect(store.bestSpeed(for: "1:2") == .superSpeedPlus)
    store.learn(key: "1:2", name: "SSD", speed: .superSpeedPlusBy2)
    #expect(store.bestSpeed(for: "1:2") == .superSpeedPlusBy2)
  }

  @Test func learningReportsWhetherAnythingChanged() {
    var store = LinkBaselineStore()
    store.learn(key: "1:2", name: "SSD", speed: .superSpeed)
    let result2 = store.learn(key: "1:2", name: "SSD", speed: .superSpeed)
    #expect(!result2)
    let result3 = store.learn(key: "1:2", name: "SSD", speed: .high)
    #expect(!result3)
    let result4 = store.learn(key: "1:2", name: "Renamed", speed: .high)
    #expect(result4)
    store.learn(key: "3:4", name: "Mouse", speed: .full)
    // Touching an older entry changes the order that eviction uses.
    let result5 = store.learn(key: "1:2", name: "Renamed", speed: .high)
    #expect(result5)
  }

  @Test func lowerAcceptsASlowerSpeedAsNormal() {
    var store = LinkBaselineStore()
    store.learn(key: "1:2", name: "SSD", speed: .superSpeedPlus)
    let result6 = store.lower(key: "1:2", to: .high)
    #expect(result6)
    #expect(store.bestSpeed(for: "1:2") == .high)
    let result7 = store.lower(key: "1:2", to: .superSpeed)
    #expect(!result7)
    let result8 = store.lower(key: "9:9", to: .low)
    #expect(!result8)
    #expect(store.bestSpeed(for: "1:2") == .high)
  }

  @Test func theOldestEntryIsEvictedBeyondTheCapacity() {
    var store = LinkBaselineStore()
    for index in 0..<LinkBaselineStore.capacity {
      store.learn(key: "k\(index)", name: "D\(index)", speed: .high)
    }
    #expect(store.entries.count == 100)
    store.learn(key: "new", name: "New", speed: .full)
    #expect(store.entries.count == 100)
    #expect(store.bestSpeed(for: "k0") == nil)
    #expect(store.bestSpeed(for: "k1") == .high)
    #expect(store.bestSpeed(for: "new") == .full)
  }

  @Test func recentlySeenDevicesSurviveEviction() {
    var store = LinkBaselineStore()
    for index in 0..<LinkBaselineStore.capacity {
      store.learn(key: "k\(index)", name: "D", speed: .high)
    }
    store.learn(key: "k0", name: "D", speed: .high)
    store.learn(key: "new", name: "New", speed: .full)
    #expect(store.bestSpeed(for: "k0") == .high)
    #expect(store.bestSpeed(for: "k1") == nil)
  }

  @Test func roundTripsAsAPlainArray() throws {
    var store = LinkBaselineStore()
    store.learn(key: "1:2", name: "SSD", speed: .superSpeed)
    store.learn(key: "3:4", name: "Mouse", speed: .full)
    let data = try JSONEncoder().encode(store)
    let object = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    #expect(object?.count == 2)
    #expect(object?.first?["key"] as? String == "1:2")
    #expect(object?.first?["bestSpeed"] as? Int == 3)
    #expect(try JSONDecoder().decode(LinkBaselineStore.self, from: data) == store)
  }

  @Test func decodingSkipsBrokenEntriesAndDuplicatesAndCaps() throws {
    var json = """
      [
        {"key": "1:2", "name": "Good", "bestSpeed": 3},
        {"key": "3:4", "name": "Unknown speed", "bestSpeed": 42},
        {"key": "5:6", "name": "Missing speed"},
        "not an object",
        {"key": "1:2", "name": "Duplicate", "bestSpeed": 4}
      ]
      """
    let store = try JSONDecoder().decode(LinkBaselineStore.self, from: Data(json.utf8))
    #expect(store.entries.map(\.key) == ["1:2"])
    #expect(store.bestSpeed(for: "1:2") == .superSpeedPlus)

    let many = (0..<150).map { #"{"key": "k\#($0)", "name": "n", "bestSpeed": 2}"# }
    json = "[" + many.joined(separator: ",") + "]"
    let capped = try JSONDecoder().decode(LinkBaselineStore.self, from: Data(json.utf8))
    #expect(capped.entries.count == 100)
    #expect(capped.entries.first?.key == "k50")
  }
}

struct HardwareAlertsPreferencesTests {
  private func decode(_ json: String) throws -> HardwareAlertsPreferences {
    try JSONDecoder().decode(HardwareAlertsPreferences.self, from: Data(json.utf8))
  }

  @Test func defaults() {
    let preferences = HardwareAlertsPreferences()
    #expect(preferences.checksCharger)
    #expect(preferences.checksUSB)
    #expect(preferences.cooldown == 600)
    #expect(preferences.baselines.entries.isEmpty)
    #expect(preferences.watch == [.charger, .usb])
  }

  @Test func watchFollowsTheToggles() {
    var preferences = HardwareAlertsPreferences()
    preferences.checksUSB = false
    #expect(preferences.watch == [.charger])
    preferences.checksCharger = false
    #expect(preferences.watch.isEmpty)
    preferences.checksUSB = true
    #expect(preferences.watch == [.usb])
  }

  @Test func roundTrips() throws {
    var preferences = HardwareAlertsPreferences()
    preferences.checksCharger = false
    preferences.cooldown = 1_200
    preferences.baselines.learn(key: "1:2", name: "SSD", speed: .superSpeed)
    let data = try JSONEncoder().encode(preferences)
    #expect(try JSONDecoder().decode(HardwareAlertsPreferences.self, from: data) == preferences)
  }

  @Test func cooldownIsClamped() throws {
    var preferences = HardwareAlertsPreferences()
    preferences.cooldown = 5
    #expect(preferences.cooldown == 60)
    preferences.cooldown = 10_000_000
    #expect(preferences.cooldown == 86_400)
    preferences.cooldown = .nan
    #expect(preferences.cooldown == 600)
    #expect(try decode(#"{"cooldown": 1}"#).cooldown == 60)
    #expect(try decode(#"{"cooldown": 1e12}"#).cooldown == 86_400)
  }

  @Test func decodingToleratesMissingUnknownAndWronglyTypedValues() throws {
    let empty = try decode("{}")
    #expect(empty == HardwareAlertsPreferences())

    let garbled = try decode(
      #"{"checksCharger": "no", "checksUSB": false, "cooldown": "soon", "baselines": 7, "extra": 1}"#
    )
    #expect(garbled.checksCharger)
    #expect(!garbled.checksUSB)
    #expect(garbled.cooldown == 600)
    #expect(garbled.baselines.entries.isEmpty)
  }
}
