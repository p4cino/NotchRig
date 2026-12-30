import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginBluetoothBattery

@MainActor
struct PluginBluetoothBatteryTests {
  private let store = InMemoryStore()
  private let hub: NotchRig
  private let source = FakeBluetoothSource()
  private let battery = FakeBatteryReader()
  private let clock = TestClock()
  private let opened = OpenedURLs()
  private let id = BluetoothBatteryPlugin.manifest.id

  init() {
    hub = NotchRig(store: store)
  }

  private func makePlugin() -> BluetoothBatteryPlugin {
    BluetoothBatteryPlugin(
      source: source,
      battery: battery,
      clock: BluetoothClock(
        now: { [clock] in clock.now }, sleep: { [clock] in try await clock.sleep($0) }),
      open: { [opened] in opened.record($0) }
    )
  }

  @discardableResult
  private func start(
    access: BluetoothAccess = .granted,
    connected: [BluetoothPeripheral] = []
  ) async throws -> BluetoothBatteryModel {
    source.access = access
    source.connected = connected
    try hub.plugins.register(BluetoothBatteryPlugin.self) { makePlugin() }
    hub.plugins.setEnabled(true, for: id)
    await settle()
    return try model()
  }

  private func model() throws -> BluetoothBatteryModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? BluetoothBatteryPlugin)
    return try #require(plugin.model)
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }

  private func elapse(_ seconds: TimeInterval) async {
    await clock.advance(by: seconds)
  }

  private func setLevel(_ percent: Int?, of peripheral: BluetoothPeripheral) {
    battery.readings[peripheral.address] = percent
  }

  // MARK: Manifest

  @Test func manifestDeclaresBluetooth() {
    let manifest = BluetoothBatteryPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchrig.bluetoothbattery"))
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .system)
    #expect(manifest.permissions == [.bluetooth])
    #expect(manifest.category == .system)
  }

  // MARK: Start

  @Test func grantedStartAdoptsConnectedDevicesSilently() async throws {
    setLevel(80, of: .mouse)
    let model = try await start(connected: [.mouse])

    #expect(source.observeCount == 1)
    // One snapshot adopts the device at start, one more reconciles at the first poll.
    #expect(source.snapshotCount == 2)
    #expect(activities.isEmpty)
    #expect(model.devices.map(\.peripheral) == [.mouse])
    #expect(model.devices.first?.battery == .level(80))
    #expect(battery.readCount == 1)
    #expect(clock.sleeperCount == 1)
  }

  @Test(arguments: [
    BluetoothAccess.undetermined, .denied, .restricted, .unavailable,
  ])
  func withoutAccessNothingRuns(access: BluetoothAccess) async throws {
    let model = try await start(access: access, connected: [.mouse])
    await elapse(1000)

    #expect(source.observeCount == 0)
    #expect(source.snapshotCount == 0)
    #expect(source.promptCount == 0)
    #expect(battery.readCount == 0)
    #expect(clock.sleeperCount == 0)
    #expect(model.devices.isEmpty)
    #expect(activities.isEmpty)
  }

  @Test func disabledPluginNeverTouchesTheSource() async throws {
    // Granted access, so that a plugin that did start would leave marks on every counter.
    source.access = .granted
    source.connected = [.mouse]
    try hub.plugins.register(BluetoothBatteryPlugin.self) { makePlugin() }
    hub.plugins.setEnabled(true, for: id)
    hub.plugins.setEnabled(false, for: id)
    let secondHub = NotchRig(store: store)
    var created = 0
    try secondHub.plugins.register(BluetoothBatteryPlugin.self) {
      created += 1
      return makePlugin()
    }
    await settle()

    #expect(created == 0)
    // The first hub started the plugin once before it was disabled; nothing more happened.
    #expect(source.observeCount == 1)
    #expect(source.liveObservations == 0)
    #expect(source.promptCount == 0)
    await elapse(1000)
    #expect(clock.sleeperCount == 0)
  }

  @Test func subscribesBeforeItTakesTheSnapshot() async throws {
    try await start(connected: [.mouse])

    #expect(source.callLog.prefix(2) == ["observe", "snapshot"])
  }

  @Test func idleWithoutDevicesSchedulesNothing() async throws {
    try await start()
    await elapse(10_000)

    #expect(clock.sleeperCount == 0)
    #expect(battery.readCount == 0)
    #expect(activities.isEmpty)
  }

  // MARK: Connect and disconnect

  @Test func connectionShowsActivityThatEndsByItself() async throws {
    try await start()
    source.connect(.airPods)
    await settle()

    #expect(activities.map(\.title) == ["AirPods Pro connected"])
    #expect(activities.first?.content == .text("Connected"))
    #expect(activities.first?.systemImage == "headphones")
    await elapse(5.5)
    #expect(activities.count == 1)
    await elapse(1)
    #expect(activities.isEmpty)
  }

  @Test func batteryArrivingLateUpdatesTheActivityInPlace() async throws {
    try await start()
    source.connect(.mouse)
    await settle()
    #expect(activities.first?.content == .text("Connected"))

    setLevel(72, of: .mouse)
    await elapse(3)
    #expect(activities.map(\.content) == [.text("72%")])

    // The update does not buy more time: the activity still ends six seconds after connecting.
    await elapse(3.5)
    #expect(activities.isEmpty)
  }

  @Test func connectionWithoutBatteryShowsUnavailableOnlyAfterTheFirstReads() async throws {
    let model = try await start()
    source.connect(.airPods)
    await settle()
    #expect(model.devices.first?.battery == .pending)

    await elapse(3)
    #expect(model.devices.first?.battery == .unavailable)
    #expect(activities.first?.content == .text("Connected"))
    await elapse(20)
    #expect(activities.isEmpty)
  }

  @Test func disconnectEndsActivityAndStopsPolling() async throws {
    let model = try await start()
    source.connect(.mouse)
    await settle()
    source.disconnect(.mouse)
    await settle()

    #expect(activities.isEmpty)
    #expect(model.devices.isEmpty)
    #expect(clock.sleeperCount == 0)
    let reads = battery.readCount
    await elapse(1000)
    #expect(battery.readCount == reads)
  }

  @Test func disconnectOfADeviceFoundByTheSnapshotIsHandled() async throws {
    let model = try await start(connected: [.mouse])
    source.disconnect(.mouse)
    await settle()

    #expect(model.devices.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func pollingContinuesWhileAnyDeviceRemains() async throws {
    let model = try await start(connected: [.mouse, .keyboard])
    source.disconnect(.mouse)
    await settle()

    #expect(model.devices.map(\.peripheral) == [.keyboard])
    #expect(clock.sleeperCount == 1)
  }

  @Test func duplicateAndUnknownEventsAreIgnored() async throws {
    let model = try await start(connected: [.mouse])
    source.emit(.connected(.mouse))
    source.emit(.disconnected(address: BluetoothPeripheral.keyboard.address))
    await settle()

    #expect(activities.isEmpty)
    #expect(model.devices.map(\.peripheral) == [.mouse])
  }

  @Test func aDeviceThatVanishedWithoutNoticeIsRemovedByTheNextPoll() async throws {
    let model = try await start(connected: [.mouse])
    source.connected = []
    await elapse(3)

    #expect(model.devices.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Polling

  @Test func pollsQuicklyAtFirstThenSlowly() async throws {
    try await start(connected: [.mouse])
    #expect(battery.readCount == 1)

    await elapse(2.9)
    #expect(battery.readCount == 1)
    await elapse(0.2)
    #expect(battery.readCount == 2)
    await elapse(15)
    #expect(battery.readCount == 3)
    await elapse(60)
    #expect(battery.readCount == 4)
    await elapse(299)
    #expect(battery.readCount == 4)
    await elapse(2)
    #expect(battery.readCount == 5)
    await elapse(300)
    #expect(battery.readCount == 6)
  }

  @Test func zeroAndOutOfRangeReadingsCountAsUnavailable() async throws {
    let model = try await start(connected: [.mouse, .keyboard])
    setLevel(0, of: .mouse)
    setLevel(150, of: .keyboard)
    await elapse(3)

    #expect(model.devices.map(\.battery) == [.unavailable, .unavailable])
    #expect(activities.isEmpty)
  }

  @Test func readingsOfDevicesThatAreNotConnectedAreIgnored() async throws {
    let model = try await start(connected: [.mouse])
    setLevel(10, of: .airPods)
    await elapse(3)

    #expect(model.devices.map(\.peripheral) == [.mouse])
    #expect(activities.isEmpty)
  }

  // MARK: Low battery

  @Test func crossingTheThresholdAlertsOncePerCrossing() async throws {
    setLevel(25, of: .mouse)
    let model = try await start(connected: [.mouse])
    #expect(activities.isEmpty)

    setLevel(19, of: .mouse)
    model.refresh()
    #expect(activities.map(\.title) == ["Magic Mouse battery low"])
    #expect(activities.first?.content == .text("19%"))
    #expect(activities.first?.priority == .timeSensitive)

    // Further drops are not new crossings and do not republish.
    setLevel(18, of: .mouse)
    model.refresh()
    setLevel(17, of: .mouse)
    model.refresh()
    #expect(activities.map(\.content) == [.text("19%")])

    await elapse(61)
    #expect(activities.isEmpty)
    #expect(model.devices.first?.isLow == true)

    // Back above threshold plus hysteresis, then down again: a new crossing.
    setLevel(26, of: .mouse)
    model.refresh()
    #expect(model.devices.first?.isLow == false)
    setLevel(15, of: .mouse)
    model.refresh()
    #expect(activities.map(\.content) == [.text("15%")])
  }

  @Test func hysteresisKeepsAWobblingLevelQuiet() async throws {
    setLevel(19, of: .mouse)
    let model = try await start(connected: [.mouse])
    #expect(activities.count == 1)
    await elapse(61)

    setLevel(22, of: .mouse)
    model.refresh()
    setLevel(19, of: .mouse)
    model.refresh()
    #expect(activities.isEmpty)
  }

  @Test func firstReadingBelowTheThresholdAlertsOnce() async throws {
    setLevel(10, of: .mouse)
    try await start(connected: [.mouse])

    #expect(activities.map(\.title) == ["Magic Mouse battery low"])
    #expect(activities.first?.systemImage == "battery.0percent")
    await elapse(3)
    #expect(activities.count == 1)
  }

  @Test func flappingAtLowBatteryDoesNotAlertAgain() async throws {
    setLevel(15, of: .mouse)
    try await start()
    source.connect(.mouse)
    await settle()
    #expect(activities.map(\.title).contains("Magic Mouse battery low"))
    await elapse(61)
    #expect(activities.isEmpty)

    source.disconnect(.mouse)
    source.connect(.mouse)
    await settle()
    // The reconnect is announced again once the cooldown is over, but the low level is not.
    #expect(activities.map(\.title) == ["Magic Mouse connected"])
  }

  @Test func lowBatteryAlertsAreCappedForTheNotch() async throws {
    for peripheral in [BluetoothPeripheral.mouse, .keyboard, .trackpad] {
      setLevel(10, of: peripheral)
    }
    try await start(connected: [.mouse, .keyboard, .trackpad])

    #expect(activities.count == BluetoothBatteryModel.maxVisibleAnnouncements)

    // The crossing that found no room is not lost: it shows once a slot is free. The clock moves
    // in steps that land exactly on the polls (3, 18, 78 s) and on the expiry (60 s), because one
    // big jump would wake them in no particular order.
    await elapse(3)
    await elapse(15)
    #expect(activities.count == BluetoothBatteryModel.maxVisibleAnnouncements)
    await elapse(42)
    #expect(activities.isEmpty)
    await elapse(18)
    #expect(activities.count == 1)
  }

  // MARK: Flapping, cooldown, bursts and wake

  @Test func flappingConnectionIsAnnouncedOnceWithinTheCooldown() async throws {
    try await start()
    source.connect(.mouse)
    await settle()
    source.disconnect(.mouse)
    await settle()
    source.connect(.mouse)
    await settle()
    #expect(activities.isEmpty)

    await elapse(31)
    source.disconnect(.mouse)
    source.connect(.mouse)
    await settle()
    #expect(activities.map(\.title) == ["Magic Mouse connected"])
    await elapse(5.5)
    #expect(activities.count == 1)
    await elapse(1)
    #expect(activities.isEmpty)
  }

  @Test func aBurstOfConnectionsIsCapped() async throws {
    let model = try await start()
    source.connect(.mouse)
    source.connect(.keyboard)
    source.connect(.airPods)
    await settle()

    #expect(activities.count == BluetoothBatteryModel.maxVisibleAnnouncements)
    #expect(model.devices.count == 3)
  }

  @Test func wakeSilencesAnnouncementsAndReconcilesLater() async throws {
    let model = try await start(connected: [.mouse])
    // Let the quick first reads pass, so that only the wake can trigger a look in the next seconds.
    await elapse(100)
    source.wake()
    await settle()

    // Devices come back in a burst: tracked, not announced.
    source.connect(.keyboard)
    await settle()
    #expect(activities.isEmpty)

    // One dropped and one returned without any event.
    source.connected = [.keyboard, .trackpad]
    await elapse(5)
    #expect(Set(model.devices.map(\.peripheral)) == [.keyboard, .trackpad])
    #expect(activities.isEmpty)

    await elapse(11)
    source.connect(.airPods)
    await settle()
    #expect(activities.map(\.title) == ["AirPods Pro connected"])
  }

  // MARK: Preferences

  @Test func connectActivityCanBeTurnedOff() async throws {
    let model = try await start()
    source.connect(.mouse)
    await settle()
    #expect(activities.count == 1)

    model.preferences.showsConnectActivity = false
    #expect(activities.isEmpty)
    source.connect(.keyboard)
    await settle()
    #expect(activities.isEmpty)
    #expect(model.devices.count == 2)
  }

  @Test func lowBatteryAlertsCanBeTurnedOff() async throws {
    setLevel(10, of: .mouse)
    let model = try await start()
    model.preferences.showsLowBatteryAlerts = false
    source.connect(.mouse)
    await settle()

    #expect(activities.map(\.title) == ["Magic Mouse connected"])
    #expect(model.devices.first?.isLow == true)
  }

  @Test func changingTheThresholdReevaluatesAndPersists() async throws {
    setLevel(25, of: .mouse)
    let model = try await start(connected: [.mouse])
    #expect(activities.isEmpty)

    model.preferences.lowBatteryThreshold = 30
    #expect(activities.map(\.title) == ["Magic Mouse battery low"])

    model.preferences.lowBatteryThreshold = 99
    #expect(model.preferences.lowBatteryThreshold == 50)
    model.preferences.showsConnectActivity = false
    model.preferences.showsLowBatteryAlerts = false

    let secondHub = NotchRig(store: store)
    try secondHub.plugins.register(BluetoothBatteryPlugin.self) { makePlugin() }
    secondHub.plugins.setEnabled(true, for: id)
    let restored = try #require(
      (secondHub.plugins.activePlugin(id) as? BluetoothBatteryPlugin)?.model)
    #expect(restored.preferences.lowBatteryThreshold == 50)
    #expect(!restored.preferences.showsConnectActivity)
    #expect(!restored.preferences.showsLowBatteryAlerts)
  }

  @Test func damagedPreferencesFallBackFieldByField() throws {
    let json = #"{"lowBatteryThreshold":"x","showsConnectActivity":false,"extra":1}"#
    let decoded = try JSONDecoder().decode(
      BluetoothBatteryPreferences.self, from: Data(json.utf8))
    #expect(decoded.lowBatteryThreshold == 20)
    #expect(!decoded.showsConnectActivity)
    #expect(decoded.showsLowBatteryAlerts)

    let outOfRange = try JSONDecoder().decode(
      BluetoothBatteryPreferences.self, from: Data(#"{"lowBatteryThreshold":1}"#.utf8))
    #expect(outOfRange.lowBatteryThreshold == 5)
  }

  // MARK: Permission

  @Test func connectButtonPromptsOnceAndThenWatches() async throws {
    source.holdsPrompt = true
    let model = try await start(access: .undetermined)
    #expect(hub.commands.search("Connect Bluetooth").count == 1)

    model.connect()
    model.connect()
    await settle()
    #expect(source.promptCount == 1)
    #expect(model.isRequestingAccess)
    #expect(source.observeCount == 0)

    source.connected = [.mouse]
    source.answerPrompt()
    await settle()
    #expect(!model.isRequestingAccess)
    #expect(model.access == .granted)
    #expect(source.observeCount == 1)
    #expect(model.devices.map(\.peripheral) == [.mouse])
    #expect(hub.commands.search("Connect Bluetooth").isEmpty)
    #expect(hub.commands.search("Refresh Bluetooth").count == 1)
  }

  @Test func refusingThePromptLeavesThePluginIdle() async throws {
    source.answer = .denied
    let model = try await start(access: .undetermined, connected: [.mouse])
    model.connect()
    await settle()

    #expect(source.promptCount == 1)
    #expect(model.access == .denied)
    #expect(source.observeCount == 0)
    #expect(source.snapshotCount == 0)
    #expect(battery.readCount == 0)
  }

  @Test func connectOnDeniedOpensSystemSettingsWithoutPrompting() async throws {
    let model = try await start(access: .denied)
    model.connect()
    await settle()

    #expect(source.promptCount == 0)
    #expect(
      opened.urls.map(\.absoluteString) == [
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
      ])
  }

  @Test(arguments: [BluetoothAccess.restricted, .unavailable])
  func connectOnUnfixableAccessDoesNothing(access: BluetoothAccess) async throws {
    let model = try await start(access: access)
    model.connect()
    await settle()

    #expect(source.promptCount == 0)
    #expect(opened.urls.isEmpty)
    #expect(hub.commands.search("Connect Bluetooth").isEmpty)
  }

  @Test func disablingWhilePromptIsOpenDiscardsItAndStartsNothing() async throws {
    source.holdsPrompt = true
    let model = try await start(access: .undetermined)
    model.connect()
    await settle()
    #expect(source.promptCount == 1)

    hub.plugins.setEnabled(false, for: id)
    await settle()
    #expect(source.promptCancelCount == 1)

    source.connected = [.mouse]
    source.answerPrompt()
    await settle()
    #expect(source.observeCount == 0)
    #expect(source.snapshotCount == 0)
    #expect(battery.readCount == 0)

    model.connect()
    await settle()
    #expect(source.promptCount == 1)
  }

  @Test func accessGrantedInSystemSettingsIsPickedUp() async throws {
    let model = try await start(access: .denied)
    source.connected = [.mouse]
    source.access = .granted
    model.checkAccess()
    await settle()

    #expect(source.observeCount == 1)
    #expect(model.devices.map(\.peripheral) == [.mouse])
  }

  @Test func accessGrantedAgainAfterARevokeStartsAFreshObservation() async throws {
    let model = try await start(connected: [.mouse])
    source.access = .denied
    model.checkAccess()
    source.access = .granted
    model.checkAccess()
    await settle()

    #expect(source.observeCount == 2)
    #expect(source.liveObservations == 1)
    #expect(model.devices.map(\.peripheral) == [.mouse])
  }

  @Test func accessRevokedTearsEverythingDown() async throws {
    let model = try await start(connected: [.mouse])
    source.access = .denied
    model.checkAccess()
    await settle()

    #expect(source.liveObservations == 0)
    #expect(model.devices.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func pollNoticesRevokedAccess() async throws {
    let model = try await start(connected: [.mouse])
    source.access = .denied
    await elapse(3)

    #expect(source.liveObservations == 0)
    #expect(model.access == .denied)
    #expect(model.devices.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Lifecycle

  @Test func stopReleasesEverythingSynchronously() async throws {
    setLevel(10, of: .mouse)
    let model = try await start(connected: [.mouse])
    source.connect(.keyboard)
    await settle()
    #expect(!activities.isEmpty)

    hub.plugins.setEnabled(false, for: id)
    // No settle: everything is gone the moment the call returns.
    #expect(source.observations.map(\.cancelCount) == [1])
    #expect(source.liveObservations == 0)
    #expect(activities.isEmpty)
    #expect(hub.commands.search("Bluetooth").isEmpty)

    await settle()
    #expect(clock.sleeperCount == 0)

    let reads = battery.readCount
    let snapshots = source.snapshotCount
    source.emit(.connected(.airPods))
    source.emit(.disconnected(address: BluetoothPeripheral.mouse.address))
    source.wake()
    model.refresh()
    model.connect()
    await elapse(1000)

    #expect(activities.isEmpty)
    #expect(battery.readCount == reads)
    #expect(source.snapshotCount == snapshots)
    #expect(source.promptCount == 0)
    #expect(clock.sleeperCount == 0)
  }

  @Test func reenablingStartsAFreshObservation() async throws {
    try await start(connected: [.mouse])
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    await settle()

    #expect(source.observeCount == 2)
    #expect(source.liveObservations == 1)
    #expect(clock.sleeperCount == 1)
  }

  @Test func manualRefreshReadsOnDemandAndIsCommandDriven() async throws {
    setLevel(60, of: .mouse)
    let model = try await start(connected: [.mouse])
    setLevel(55, of: .mouse)
    let command = try #require(hub.commands.search("Refresh Bluetooth").first)
    #expect(hub.commands.perform(command.id))

    #expect(model.devices.first?.battery == .level(55))
  }
}
