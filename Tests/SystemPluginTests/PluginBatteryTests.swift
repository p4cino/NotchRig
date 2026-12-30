import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginBattery

@MainActor
struct PluginBatteryTests {
  @MainActor
  final class FakeBatteryProvider: BatteryProvider {
    var snapshot: BatterySnapshot
    private(set) var readCount = 0
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isObserving = false
    private(set) var onChange: (@MainActor () -> Void)?

    init(snapshot: BatterySnapshot = .stub()) {
      self.snapshot = snapshot
    }

    func readSnapshot() -> BatterySnapshot {
      readCount += 1
      return snapshot
    }

    func startObserving(_ onChange: @escaping @MainActor () -> Void) {
      startCount += 1
      isObserving = true
      self.onChange = onChange
    }

    func stopObserving() {
      stopCount += 1
      isObserving = false
      onChange = nil
    }

    func emit(_ next: BatterySnapshot) {
      snapshot = next
      onChange?()
    }
  }

  private let store = InMemoryStore()
  private let hub: NotchRig
  private let id = BatteryPlugin.manifest.id

  init() {
    hub = NotchRig(store: store)
  }

  @discardableResult
  private func start(with snapshot: BatterySnapshot = .stub()) throws -> FakeBatteryProvider {
    let provider = FakeBatteryProvider(snapshot: snapshot)
    try hub.plugins.register(BatteryPlugin.self) {
      BatteryPlugin(provider: provider)
    }
    return provider
  }

  private func activeModel() throws -> BatteryModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? BatteryPlugin)
    return try #require(plugin.model)
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }

  private func perform(_ query: String) throws {
    let command = try #require(hub.commands.search(query).first)
    #expect(hub.commands.perform(command.id))
  }

  // MARK: Manifest

  @Test func manifestDefaults() {
    #expect(BatteryPlugin.manifest.id == PluginID("dev.notchrig.battery"))
    #expect(BatteryPlugin.manifest.isEnabledByDefault)
    #expect(BatteryPlugin.manifest.permissions.isEmpty)
    #expect(BatteryPlugin.manifest.category == .system)
  }

  // MARK: Parser & Formatting

  @Test func parseEmptyAndMissingCapacityReturnsNoBattery() {
    let empty = BatterySnapshot.parse(sources: [], isLowPowerMode: true, watts: -12.0)
    #expect(!empty.hasBattery)
    #expect(empty.percentage == nil)
    #expect(empty.powerSource == .acPower)
    #expect(empty.chargeState == .noBattery)
    #expect(empty.isLowPowerMode)
    #expect(empty.timeRemainingMinutes == nil)
    #expect(empty.watts == nil)
    #expect(empty.systemImage == "powerplug.fill")
    #expect(empty.statusTitle == "AC Power")

    let missing = RawPowerSource(type: "InternalBattery", powerSourceState: "Battery Power")
    let parsed = BatterySnapshot.parse(sources: [missing], isLowPowerMode: false)
    #expect(!parsed.hasBattery)
  }

  @Test func parseClampsCapacityAndHandlesZeroMax() {
    let zeroMax = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "Battery Power",
      currentCapacity: 50,
      maxCapacity: 0
    )
    #expect(BatterySnapshot.parse(sources: [zeroMax], isLowPowerMode: false).percentage == 0)

    let negative = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "Battery Power",
      currentCapacity: -10,
      maxCapacity: 100
    )
    #expect(BatterySnapshot.parse(sources: [negative], isLowPowerMode: false).percentage == 0)

    let over = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "Battery Power",
      currentCapacity: 120,
      maxCapacity: 100
    )
    #expect(BatterySnapshot.parse(sources: [over], isLowPowerMode: false).percentage == 100)
  }

  @Test func parsePrefersInternalBatteryOverUPSAndFallsBackIfIncomplete() {
    let ups = RawPowerSource(
      type: "UPS",
      powerSourceState: "UPS Power",
      currentCapacity: 40,
      maxCapacity: 100
    )
    let internalBattery = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "Battery Power",
      currentCapacity: 82,
      maxCapacity: 100
    )
    let selected = BatterySnapshot.parse(sources: [ups, internalBattery], isLowPowerMode: false)
    #expect(selected.percentage == 82)
    #expect(selected.powerSource == .battery)

    let incompleteInternal = RawPowerSource(type: "InternalBattery", powerSourceState: "AC Power")
    let fallback = BatterySnapshot.parse(
      sources: [incompleteInternal, ups], isLowPowerMode: false)
    #expect(fallback.percentage == 40)
    #expect(fallback.powerSource == .ups)
  }

  @Test func parseOptimizedChargingOnHold() {
    let hold = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "AC Power",
      currentCapacity: 80,
      maxCapacity: 100,
      isCharging: false,
      isCharged: false,
      timeToFullChargeMinutes: 30
    )
    let parsed = BatterySnapshot.parse(sources: [hold], isLowPowerMode: false)
    #expect(parsed.chargeState == .pluggedInNotCharging)
    #expect(parsed.statusTitle == "Plugged In · On Hold")
    #expect(parsed.timeRemainingMinutes == nil)
    #expect(parsed.systemImage == "battery.75percent")
  }

  @Test func parseTimeRemainingRejectsNegativeAndUsesValidFallback() {
    let unknown = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "Battery Power",
      currentCapacity: 50,
      maxCapacity: 100,
      timeToEmptyMinutes: -1
    )
    #expect(
      BatterySnapshot.parse(
        sources: [unknown], isLowPowerMode: false, fallbackTimeRemainingSeconds: -2
      ).timeRemainingMinutes == nil)
    #expect(
      BatterySnapshot.parse(
        sources: [unknown], isLowPowerMode: false, fallbackTimeRemainingSeconds: .infinity
      ).timeRemainingMinutes == nil)
    #expect(
      BatterySnapshot.parse(
        sources: [unknown], isLowPowerMode: false, fallbackTimeRemainingSeconds: .nan
      ).timeRemainingMinutes == nil)
    #expect(
      BatterySnapshot.parse(
        sources: [unknown], isLowPowerMode: false, fallbackTimeRemainingSeconds: 5400
      ).timeRemainingMinutes == 90)
    #expect(
      BatterySnapshot.parse(
        sources: [unknown], isLowPowerMode: false, fallbackTimeRemainingSeconds: 1e22
      ).timeRemainingMinutes == nil)

    let charging = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "AC Power",
      currentCapacity: 50,
      maxCapacity: 100,
      isCharging: true
    )
    #expect(
      BatterySnapshot.parse(
        sources: [charging], isLowPowerMode: false, fallbackTimeRemainingSeconds: 5400
      ).timeRemainingMinutes == nil)
  }

  @Test func parseExtremeCapacityDoesNotOverflow() {
    let huge = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "Battery Power",
      currentCapacity: .max,
      maxCapacity: 1
    )
    #expect(BatterySnapshot.parse(sources: [huge], isLowPowerMode: false).percentage == 100)

    let hugeNegative = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "Battery Power",
      currentCapacity: .min,
      maxCapacity: 1
    )
    #expect(BatterySnapshot.parse(sources: [hugeNegative], isLowPowerMode: false).percentage == 0)
  }

  @Test func parseSanitizesWatts() {
    let source = RawPowerSource(
      type: "InternalBattery",
      powerSourceState: "Battery Power",
      currentCapacity: 50,
      maxCapacity: 100
    )
    #expect(
      BatterySnapshot.parse(sources: [source], isLowPowerMode: false, watts: .nan).watts == nil)
    #expect(
      BatterySnapshot.parse(sources: [source], isLowPowerMode: false, watts: .infinity).watts == nil
    )
    let negativeZero = BatterySnapshot.parse(
      sources: [source], isLowPowerMode: false, watts: -0.0
    ).watts
    #expect(negativeZero == 0.0)
    #expect(negativeZero?.sign == .plus)
  }

  @Test(arguments: [
    (nil as Int?, nil as String?),
    (-1, nil),
    (0, "<1m"),
    (45, "45m"),
    (60, "1h"),
    (135, "2h 15m"),
  ])
  func formattedTimeRemainingBuckets(minutes: Int?, expected: String?) {
    let snapshot = BatterySnapshot.stub(timeRemainingMinutes: minutes)
    #expect(snapshot.formattedTimeRemaining == expected)
  }

  @Test(arguments: [
    (5, BatteryChargeState.onBattery, "battery.0percent"),
    (10, .onBattery, "battery.0percent"),
    (25, .onBattery, "battery.25percent"),
    (50, .onBattery, "battery.50percent"),
    (75, .onBattery, "battery.75percent"),
    (95, .onBattery, "battery.100percent"),
    (50, .charging, "battery.100percent.bolt"),
    (100, .charged, "battery.100percent"),
    (80, .pluggedInNotCharging, "battery.75percent"),
    (0, .noBattery, "powerplug.fill"),
  ])
  func systemImageBuckets(percentage: Int, state: BatteryChargeState, expected: String) {
    let snapshot = BatterySnapshot(
      hasBattery: state != .noBattery,
      percentage: state == .noBattery ? nil : percentage,
      powerSource: state == .onBattery ? .battery : .acPower,
      chargeState: state,
      isLowPowerMode: false,
      timeRemainingMinutes: nil,
      watts: nil
    )
    #expect(snapshot.systemImage == expected)
  }

  // MARK: Live Activity & State Transitions

  @Test func stateTransitionsUpdateLiveActivity() throws {
    let provider = try start(with: .stub(percentage: 72, chargeState: .onBattery))
    let initial = try #require(activities.first)
    #expect(initial.title == "Battery")
    #expect(initial.systemImage == "battery.75percent")
    #expect(initial.content == .text("72%"))
    #expect(initial.priority == .ambient)

    provider.emit(.stub(percentage: 73, powerSource: .acPower, chargeState: .charging))
    let charging = try #require(activities.first)
    #expect(charging.systemImage == "battery.100percent.bolt")
    #expect(charging.content == .text("73%"))
    #expect(charging.priority == .ambient)

    provider.emit(.stub(percentage: 100, powerSource: .acPower, chargeState: .charged))
    #expect(activities.first?.systemImage == "battery.100percent")
    #expect(activities.first?.content == .text("100%"))

    provider.emit(.stub(percentage: 18, chargeState: .onBattery))
    let low = try #require(activities.first)
    #expect(low.priority == .standard)
    #expect(low.systemImage == "battery.25percent")

    provider.emit(.stub(percentage: 9, chargeState: .onBattery))
    let critical = try #require(activities.first)
    #expect(critical.priority == .timeSensitive)
    #expect(critical.systemImage == "battery.0percent")

    provider.emit(.stub(percentage: 42, chargeState: .onBattery, isLowPowerMode: true))
    #expect(activities.first?.content == .text("42% LPM"))

    provider.emit(
      .stub(percentage: 42, powerSource: .acPower, chargeState: .charging, isLowPowerMode: true))
    #expect(activities.first?.content == .text("42%"))

    provider.emit(.noBattery)
    #expect(activities.isEmpty)
  }

  @Test func visibilityModesControlLiveActivity() throws {
    let provider = try start(with: .stub(percentage: 65, chargeState: .onBattery))
    let model = try activeModel()
    #expect(activities.count == 1)

    model.preferences.visibility = .whenChargingOrLow
    #expect(activities.isEmpty)

    provider.emit(.stub(percentage: 65, powerSource: .acPower, chargeState: .charging))
    #expect(activities.count == 1)

    provider.emit(.stub(percentage: 65, chargeState: .onBattery, isLowPowerMode: true))
    #expect(activities.count == 1)

    provider.emit(.stub(percentage: 20, chargeState: .onBattery))
    #expect(activities.count == 1)

    model.preferences.visibility = .never
    #expect(activities.isEmpty)
  }

  @Test func refreshCommandReadsNewSnapshot() throws {
    let provider = try start(with: .stub(percentage: 55))
    let readsAfterStart = provider.readCount

    provider.snapshot = .stub(percentage: 49)
    try perform("refresh battery")
    #expect(provider.readCount == readsAfterStart + 1)
    #expect(try activeModel().snapshot.percentage == 49)
    #expect(activities.first?.content == .text("49%"))
  }

  // MARK: Lifecycle

  @Test func disablingStopsObservingAndReleasesModel() throws {
    weak var model: BatteryModel?
    let provider = try start(with: .stub(percentage: 60))
    model = (hub.plugins.activePlugin(id) as? BatteryPlugin)?.model
    let staleCallback = try #require(provider.onChange)
    let readsBeforeStop = provider.readCount

    #expect(model != nil)
    #expect(provider.isObserving)
    #expect(!activities.isEmpty)
    #expect(!hub.commands.search("battery").isEmpty)

    hub.plugins.setEnabled(false, for: id)
    #expect(provider.stopCount == 1)
    #expect(!provider.isObserving)
    #expect(activities.isEmpty)
    #expect(hub.commands.search("battery").isEmpty)
    #expect(model == nil)

    // Stale callback fired after disable must not read or republish.
    staleCallback()
    #expect(provider.readCount == readsBeforeStop)
    #expect(activities.isEmpty)
  }

  @Test func persistedDisabledPluginNeverInstantiatesOrReads() throws {
    let provider = FakeBatteryProvider()
    var factoryCalls = 0
    hub.settings.values = try JSONDecoder().decode(
      NotchSettings.Values.self, from: Data(#"{"pluginOverrides": {"\#(id)": false}}"#.utf8))
    try hub.plugins.register(BatteryPlugin.self) {
      factoryCalls += 1
      return BatteryPlugin(provider: provider)
    }

    #expect(factoryCalls == 0)
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(provider.readCount == 0)
    #expect(provider.startCount == 0)
  }

  // MARK: Preferences

  @Test func preferencesSurviveDisableAndReenable() throws {
    try start()
    let model = try activeModel()
    model.preferences.visibility = .whenChargingOrLow
    model.preferences.lowBatteryThreshold = 35
    let expected = model.preferences

    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    #expect(try activeModel().preferences == expected)
  }

  @Test(arguments: [(-10, 5), (0, 5), (25, 25), (95, 50)])
  func clampsThresholdAndFallsBackOnCorruptJSON(threshold: Int, expected: Int) throws {
    var preferences = BatteryPreferences()
    preferences.lowBatteryThreshold = threshold
    #expect(preferences.lowBatteryThreshold == expected)

    let json = Data(#"{"visibility": "Bogus", "lowBatteryThreshold": \#(threshold)}"#.utf8)
    let decoded = try JSONDecoder().decode(BatteryPreferences.self, from: json)
    #expect(decoded.lowBatteryThreshold == expected)
    #expect(decoded.visibility == .always)
  }
}

extension BatterySnapshot {
  fileprivate static func stub(
    percentage: Int = 80,
    powerSource: PowerSourceKind = .battery,
    chargeState: BatteryChargeState = .onBattery,
    isLowPowerMode: Bool = false,
    timeRemainingMinutes: Int? = nil,
    watts: Double? = nil
  ) -> BatterySnapshot {
    BatterySnapshot(
      hasBattery: true,
      percentage: percentage,
      powerSource: powerSource,
      chargeState: chargeState,
      isLowPowerMode: isLowPowerMode,
      timeRemainingMinutes: timeRemainingMinutes,
      watts: watts
    )
  }
}
