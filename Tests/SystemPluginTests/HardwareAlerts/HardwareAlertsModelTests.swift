import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginHardwareAlerts

@MainActor
final class ModelHarness {
  let host = RecordingPluginHost()
  let store = InMemoryStore()
  let source = FakeHardwareEventSource()
  let clock = ManualAlertClock()
  let context: PluginContext
  private(set) var plugin: HardwareAlertsPlugin

  /// The model's identity for the default fixture device.
  static let ssdKey = "1452:4660"

  init(
    preferences: HardwareAlertsPreferences? = nil,
    attached: [USBLink] = [],
    charger: ChargerReading? = nil
  ) throws {
    context = PluginContext(manifest: HardwareAlertsPlugin.manifest, host: host, store: store)
    if let preferences {
      try context.setPreference(preferences, forKey: HardwareAlertsModel.preferencesKey)
    }
    source.attached = attached
    source.charger = charger
    plugin = HardwareAlertsPlugin(source: source, clock: clock.alertClock)
  }

  /// Preferences that already know the default fixture device at `speed`.
  static func knowing(_ speed: USBSpeed, cooldown: TimeInterval = 600)
    -> HardwareAlertsPreferences
  {
    var preferences = HardwareAlertsPreferences()
    preferences.cooldown = cooldown
    preferences.baselines.learn(key: ssdKey, name: "Portable SSD", speed: speed)
    return preferences
  }

  var model: HardwareAlertsModel {
    get throws { try #require(plugin.model) }
  }

  var savedPreferences: HardwareAlertsPreferences? {
    context.preference(HardwareAlertsPreferences.self, forKey: HardwareAlertsModel.preferencesKey)
  }

  func start() {
    plugin.start(context: context)
  }

  /// A new plugin instance on the same source, as the host creates one for each enable.
  func restart() {
    plugin = HardwareAlertsPlugin(source: source, clock: clock.alertClock)
    plugin.start(context: context)
  }

  /// Arrives and waits out the settle delay.
  func arrive(_ link: USBLink) async {
    source.emit(.usbArrived(link))
    await clock.advance(by: HardwareAlertsModel.usbSettleDelay)
  }

  /// Runs the full confirmation window with the charger reading as it is now.
  func confirmCharger() async {
    for _ in 0..<HardwareAlertsModel.confirmationReads {
      await clock.advance(by: HardwareAlertsModel.confirmationInterval)
    }
  }
}

private func ssd(_ entryID: UInt64, speed: USBSpeed, name: String = "Portable SSD") -> USBLink {
  Fixture.usb(entryID, speed: speed, vendor: 1452, product: 4660, name: name)
}

@MainActor
struct HardwareAlertsLifecycleTests {
  @Test func manifestIsPromptFreeAndOnByDefault() {
    let manifest = HardwareAlertsPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchhub.hardware-alerts"))
    #expect(manifest.permissions.isEmpty)
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .system)
    #expect(manifest.category == .system)
  }

  @Test func startRegistersTheSourceOnceForBothChecksAndDoesNothingElse() throws {
    let harness = try ModelHarness()
    harness.start()
    #expect(harness.source.startCalls == [[.charger, .usb]])
    #expect(harness.source.isObserving)
    #expect(harness.clock.sleeperCount == 0)
    #expect(harness.host.published.isEmpty)
    #expect(harness.host.commandSets.isEmpty)
    #expect(harness.host.endedKeys.isEmpty)
  }

  @Test func onlyTheSwitchedOnChecksAreWatched() throws {
    var chargerOnly = HardwareAlertsPreferences()
    chargerOnly.checksUSB = false
    let first = try ModelHarness(preferences: chargerOnly)
    first.start()
    #expect(first.source.startCalls == [.charger])

    var usbOnly = HardwareAlertsPreferences()
    usbOnly.checksCharger = false
    let second = try ModelHarness(preferences: usbOnly)
    second.start()
    #expect(second.source.startCalls == [.usb])
  }

  @Test func withBothChecksOffNothingIsRegisteredOrRead() throws {
    var preferences = HardwareAlertsPreferences()
    preferences.checksCharger = false
    preferences.checksUSB = false
    let harness = try ModelHarness(preferences: preferences, charger: Fixture.underpowered)
    harness.start()
    #expect(harness.source.startCalls.isEmpty)
    #expect(!harness.source.isObserving)
    #expect(harness.source.readCount == 0)
    #expect(harness.clock.sleeperCount == 0)
  }

  @Test func wakeDropsArrivalsUntilTheBusSettles() async throws {
    let harness = try ModelHarness(
      preferences: ModelHarness.knowing(.superSpeed), charger: Fixture.healthy)
    harness.start()

    // Every USB device re-enumerates after sleep, often at a lower speed first. Judging those
    // arrivals would raise a false "slower than before" alert and burn the cooldown.
    harness.source.emit(.woke)
    harness.source.emit(.usbArrived(ssd(1, speed: .high)))
    await harness.clock.advance(by: HardwareAlertsModel.usbSettleDelay)
    #expect(harness.host.published.isEmpty)

    // Once the quiet window passes, a real arrival is judged again.
    await harness.clock.advance(by: HardwareAlertsModel.wakeQuietWindow)
    await harness.arrive(ssd(1, speed: .high))
    #expect(harness.host.published.count == 1)
  }

  @Test func stopUnregistersAndNothingIsDeliveredAfterwards() async throws {
    let harness = try ModelHarness(
      preferences: ModelHarness.knowing(.superSpeed), charger: Fixture.underpowered)
    harness.start()
    harness.plugin.stop()
    #expect(!harness.source.isObserving)

    harness.source.emit(.usbArrived(ssd(1, speed: .high)))
    harness.source.emitLate(.usbArrived(ssd(1, speed: .high)))
    harness.source.emitLate(.powerSourceChanged)
    harness.source.emitLate(.usbRemoved(entryID: 1))
    await harness.clock.advance(by: 120)
    #expect(harness.host.published.isEmpty)
    #expect(harness.clock.sleeperCount == 0)
  }

  @Test func stopCancelsPendingWaitsEndsTheActivityAndClearsCommands() async throws {
    let harness = try ModelHarness(
      preferences: ModelHarness.knowing(.superSpeed), charger: Fixture.healthy)
    harness.start()
    await harness.arrive(ssd(1, speed: .high))
    harness.source.emit(.usbArrived(ssd(2, speed: .high, name: "Second")))
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await settle()
    #expect(harness.clock.sleeperCount == 2)
    #expect(harness.host.currentActivity != nil)

    harness.plugin.stop()
    await settle()
    #expect(harness.clock.sleeperCount == 0)
    #expect(harness.host.currentActivity == nil)
    #expect(harness.host.currentCommandKeys.isEmpty)

    let published = harness.host.published.count
    await harness.clock.advance(by: 300)
    #expect(harness.host.published.count == published)
  }

  @Test func stopIsIdempotent() async throws {
    let harness = try ModelHarness()
    harness.start()
    let model = try harness.model
    model.stop()
    model.stop()
    harness.plugin.stop()
    harness.plugin.stop()
    #expect(harness.host.endedKeys == ["alert"])
    #expect(harness.host.commandSets.count == 1)
  }

  @Test func repeatedStartStopCyclesLeaveNothingBehind() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    for cycle in 1...3 {
      harness.restart()
      #expect(harness.source.startCalls.count == cycle)
      #expect(harness.source.isObserving)
      harness.source.emit(.usbArrived(ssd(UInt64(cycle), speed: .high)))
      harness.plugin.stop()
      #expect(!harness.source.isObserving)
      await settle()
      #expect(harness.clock.sleeperCount == 0)
    }
    harness.source.emitLate(.usbArrived(ssd(9, speed: .high)))
    await harness.clock.advance(by: 60)
    #expect(harness.host.published.isEmpty)
  }

  @Test func eventsFromAnEarlierObservationAreDroppedAfterARestart() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    harness.plugin.stop()
    harness.restart()
    // The handler of the first observation is stale; only the new one is current.
    harness.source.emitLate(.usbArrived(ssd(1, speed: .high)))
    await harness.clock.advance(by: 5)
    #expect(harness.host.published.count == 1)
    #expect(harness.host.currentActivity != nil)
  }

  @Test func aDisabledContextCannotBringBackAnythingAfterStop() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    harness.source.emit(.usbArrived(ssd(1, speed: .high)))
    harness.context.invalidate()
    await harness.clock.advance(by: 5)
    #expect(harness.host.published.isEmpty)
  }
}

@MainActor
struct HardwareAlertsUSBTests {
  @Test func initialDevicesNeverAlertAndOnlyLearnBaselines() async throws {
    // Known at 5 Gb/s, but attached at 480 Mb/s when observation begins: not a connection.
    let harness = try ModelHarness(
      preferences: ModelHarness.knowing(.superSpeed),
      attached: [
        ssd(1, speed: .high), Fixture.usb(2, speed: .superSpeedPlus, vendor: 9, product: 9),
      ]
    )
    harness.start()
    await harness.clock.advance(by: 60)
    #expect(harness.host.published.isEmpty)
    #expect(harness.clock.sleeperCount == 0)

    let saved = try #require(harness.savedPreferences)
    #expect(saved.baselines.bestSpeed(for: ModelHarness.ssdKey) == .superSpeed)
    #expect(saved.baselines.bestSpeed(for: "9:9") == .superSpeedPlus)
  }

  @Test func initialHubsAreNotLearned() throws {
    let harness = try ModelHarness(attached: [Fixture.usb(1, speed: .high, isHub: true)])
    harness.start()
    #expect(try harness.model.preferences.baselines.entries.isEmpty)
  }

  @Test func aSlowArrivalAlertsOnlyAfterTheSettleDelay() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    harness.source.emit(.usbArrived(ssd(10, speed: .high)))
    await harness.clock.advance(by: 1.5)
    #expect(harness.host.published.isEmpty)

    await harness.clock.advance(by: 0.5)
    let activity = try #require(harness.host.currentActivity)
    #expect(activity.key == "alert")
    #expect(activity.title == "Portable SSD")
    #expect(activity.content == .text("USB 480 Mb/s"))
    #expect(activity.priority == .standard)
    #expect(activity.action == .init(title: "Dismiss", commandKey: "dismiss-alert"))
    #expect(harness.host.currentCommandKeys == ["dismiss-alert"])
    #expect(harness.host.published.count == 1)

    let message = try #require(try harness.model.alerts.first?.message)
    #expect(message.contains("480 Mb/s"))
    #expect(message.contains("5 Gb/s"))
  }

  @Test func aFirstEverArrivalLearnsItsSpeedWithoutAlerting() async throws {
    let harness = try ModelHarness()
    harness.start()
    await harness.arrive(ssd(10, speed: .high))
    #expect(harness.host.published.isEmpty)
    #expect(harness.savedPreferences?.baselines.bestSpeed(for: ModelHarness.ssdKey) == .high)
  }

  @Test func aFasterArrivalRaisesTheBaseline() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.high))
    harness.start()
    await harness.arrive(ssd(10, speed: .superSpeedPlus))
    #expect(harness.host.published.isEmpty)
    #expect(
      harness.savedPreferences?.baselines.bestSpeed(for: ModelHarness.ssdKey) == .superSpeedPlus)
  }

  @Test func theSameSpeedAsTheBaselineIsFine() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    await harness.arrive(ssd(10, speed: .superSpeed))
    #expect(harness.host.published.isEmpty)
  }

  @Test func hubsAreNeverJudged() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    harness.source.emit(
      .usbArrived(Fixture.usb(10, speed: .high, vendor: 1452, product: 4660, isHub: true)))
    await harness.clock.advance(by: 10)
    #expect(harness.host.published.isEmpty)
    #expect(harness.clock.sleeperCount == 0)
  }

  @Test func removalDuringTheSettleDelayDropsTheArrival() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    harness.source.emit(.usbArrived(ssd(10, speed: .high)))
    await harness.clock.advance(by: 1)
    harness.source.emit(.usbRemoved(entryID: 10))
    await settle()
    #expect(harness.clock.sleeperCount == 0)
    await harness.clock.advance(by: 10)
    #expect(harness.host.published.isEmpty)
    #expect(harness.savedPreferences?.baselines.bestSpeed(for: ModelHarness.ssdKey) == .superSpeed)
  }

  @Test func aReEnumerationAtSuperSpeedIsNotASlowLink() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    // It first appears at high speed, resets, and comes back as a new registry entry.
    harness.source.emit(.usbArrived(ssd(10, speed: .high)))
    await harness.clock.advance(by: 0.5)
    harness.source.emit(.usbRemoved(entryID: 10))
    harness.source.emit(.usbArrived(ssd(11, speed: .superSpeed)))
    await harness.clock.advance(by: 2)
    #expect(harness.host.published.isEmpty)
    #expect(harness.clock.sleeperCount == 0)
  }

  @Test func oneSleepingTaskServesEveryPendingArrival() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    harness.source.emit(.usbArrived(ssd(10, speed: .high)))
    await harness.clock.advance(by: 1)
    harness.source.emit(
      .usbArrived(Fixture.usb(11, speed: .full, vendor: 7, product: 7, name: "Mouse")))
    await settle()
    #expect(harness.clock.sleeperCount == 1)

    // The first settles after 2 s in total; the second needs another second.
    await harness.clock.advance(by: 1)
    #expect(harness.host.currentActivity?.content == .text("USB 480 Mb/s"))
    #expect(harness.clock.sleeperCount == 1)
    await harness.clock.advance(by: 1)
    // The mouse has no baseline, so it only learns.
    #expect(harness.host.published.count == 1)
    #expect(harness.clock.sleeperCount == 0)
    #expect(harness.savedPreferences?.baselines.bestSpeed(for: "7:7") == .full)
  }

  @Test func unpluggingTheDeviceEndsTheAlert() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    await harness.arrive(ssd(10, speed: .high))
    #expect(harness.host.currentActivity != nil)

    harness.source.emit(.usbRemoved(entryID: 10))
    #expect(harness.host.currentActivity == nil)
    #expect(harness.host.endedKeys == ["alert"])
    #expect(harness.host.currentCommandKeys.isEmpty)
    #expect(try harness.model.alerts.isEmpty)
  }

  @Test func replugWithinTheCooldownIsSilentAndAfterItAlertsAgain() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed, cooldown: 600))
    harness.start()
    await harness.arrive(ssd(10, speed: .high))
    harness.source.emit(.usbRemoved(entryID: 10))
    #expect(harness.host.published.count == 1)

    await harness.clock.advance(by: 100)
    await harness.arrive(ssd(11, speed: .high))
    #expect(harness.host.published.count == 1)
    harness.source.emit(.usbRemoved(entryID: 11))

    await harness.clock.advance(by: 600)
    await harness.arrive(ssd(12, speed: .high))
    #expect(harness.host.published.count == 2)
    #expect(harness.host.currentActivity != nil)
  }

  @Test func flappingTwentyTimesWithinTheCooldownAlertsOnce() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed, cooldown: 600))
    harness.start()
    for cycle in 0..<20 {
      let entryID = UInt64(100 + cycle)
      await harness.arrive(ssd(entryID, speed: .high))
      harness.source.emit(.usbRemoved(entryID: entryID))
      await harness.clock.advance(by: 5)
    }
    #expect(harness.host.published.count == 1)
    #expect(harness.host.currentActivity == nil)
  }

  @Test func dismissLowersTheBaselineSoTheSameLinkIsNormalNextTime() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed, cooldown: 60))
    harness.start()
    await harness.arrive(ssd(10, speed: .high))
    harness.host.performCommand("dismiss-alert")

    #expect(harness.host.currentActivity == nil)
    #expect(harness.host.currentCommandKeys.isEmpty)
    #expect(harness.savedPreferences?.baselines.bestSpeed(for: ModelHarness.ssdKey) == .high)

    harness.source.emit(.usbRemoved(entryID: 10))
    await harness.clock.advance(by: 120)
    await harness.arrive(ssd(11, speed: .high))
    #expect(harness.host.published.count == 1)
  }

  @Test func dismissedAlertsStayDismissedUntilTheNextConnection() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    await harness.arrive(ssd(10, speed: .high))
    try harness.model.dismiss(#require(harness.model.alerts.first))
    #expect(try harness.model.alerts.isEmpty)
    // Another event for the same connection (a duplicate arrival) stays quiet.
    await harness.arrive(ssd(10, speed: .high))
    #expect(harness.host.published.count == 1)
  }

  @Test func twoDevicesAreIndependentAndTheCountAppearsInThePill() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    try harness.model.preferences.baselines.learn(
      key: "7:7", name: "Camera", speed: .superSpeedPlus)

    await harness.arrive(ssd(10, speed: .high))
    #expect(harness.host.currentActivity?.content == .text("USB 480 Mb/s"))

    await harness.arrive(
      Fixture.usb(11, speed: .superSpeed, vendor: 7, product: 7, name: "Camera"))
    let activity = try #require(harness.host.currentActivity)
    #expect(activity.content == .text("USB 5 Gb/s +1"))
    #expect(activity.title == "Camera")
    #expect(try harness.model.alerts.count == 2)
    #expect(harness.host.currentCommandKeys == ["dismiss-alert"])

    harness.source.emit(.usbRemoved(entryID: 11))
    #expect(harness.host.currentActivity?.content == .text("USB 480 Mb/s"))

    harness.host.performCommand("dismiss-alert")
    #expect(harness.host.currentActivity == nil)
    // Dismissing accepted the slower SSD speed only.
    #expect(harness.savedPreferences?.baselines.bestSpeed(for: ModelHarness.ssdKey) == .high)
    #expect(harness.savedPreferences?.baselines.bestSpeed(for: "7:7") == .superSpeedPlus)
  }

  @Test func theCommandDismissesEveryShownAlert() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    try harness.model.preferences.baselines.learn(
      key: "7:7", name: "Camera", speed: .superSpeedPlus)
    await harness.arrive(ssd(10, speed: .high))
    await harness.arrive(
      Fixture.usb(11, speed: .superSpeed, vendor: 7, product: 7, name: "Camera"))
    #expect(try harness.model.alerts.count == 2)

    harness.host.performCommand("dismiss-alert")
    #expect(try harness.model.alerts.isEmpty)
    #expect(harness.host.currentActivity == nil)
    #expect(harness.host.endedKeys == ["alert"])
  }

  @Test func theActivityIsRepublishedOnlyWhenItChanges() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    await harness.arrive(ssd(10, speed: .high))
    // A duplicate event for the same connection changes nothing.
    await harness.arrive(ssd(10, speed: .high))
    #expect(harness.host.published.count == 1)
    #expect(harness.host.commandSets.count == 1)
  }
}

@MainActor
struct HardwareAlertsChargerTests {
  @Test func aCandidateMustPersistThroughTheWholeConfirmationWindow() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await settle()
    #expect(harness.clock.sleeperCount == 1)

    await harness.clock.advance(by: 15)
    await harness.clock.advance(by: 15)
    await harness.clock.advance(by: 14)
    #expect(harness.host.published.isEmpty)

    await harness.clock.advance(by: 1)
    let activity = try #require(harness.host.currentActivity)
    #expect(activity.title == "Charger")
    #expect(activity.content == .text("30 W charger"))
    #expect(activity.priority == .standard)
    #expect(harness.host.currentCommandKeys == ["dismiss-alert"])
    #expect(harness.clock.sleeperCount == 0)
  }

  @Test func theWordingSaysTheLoadExceedsTheCharger() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.confirmCharger()

    let alert = try #require(try harness.model.alerts.first)
    #expect(alert.message.contains("load exceeds"))
    #expect(alert.message.contains("30 W"))
    #expect(alert.message.contains("12 W"))
    let everything = [alert.title, alert.pillText, alert.message].joined(separator: " ")
      .lowercased()
    #expect(!everything.contains("bad"))
    #expect(!everything.contains("faulty"))
  }

  @Test func theCandidateDisappearingCancelsTheConfirmation() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.clock.advance(by: 15)

    harness.source.charger = Fixture.healthy
    harness.source.emit(.powerSourceChanged)
    await settle()
    #expect(harness.clock.sleeperCount == 0)
    await harness.clock.advance(by: 120)
    #expect(harness.host.published.isEmpty)
  }

  @Test func aReadThatIsNoLongerACandidateEndsTheWindowWithoutAnAlert() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.clock.advance(by: 15)
    await harness.clock.advance(by: 15)

    harness.source.charger = Fixture.healthy
    await harness.clock.advance(by: 15)
    #expect(harness.clock.sleeperCount == 0)
    await harness.clock.advance(by: 120)
    #expect(harness.host.published.isEmpty)
  }

  @Test func unpluggingDuringTheWindowCancelsIt() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.clock.advance(by: 15)

    harness.source.charger = Fixture.unplugged
    harness.source.emit(.powerSourceChanged)
    await settle()
    #expect(harness.clock.sleeperCount == 0)
    await harness.clock.advance(by: 120)
    #expect(harness.host.published.isEmpty)
  }

  @Test func furtherEventsWhileConfirmingDoNotRestartTheWindow() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.clock.advance(by: 10)
    harness.source.emit(.powerSourceChanged)
    harness.source.emit(.powerSourceChanged)
    await settle()
    #expect(harness.clock.sleeperCount == 1)

    await harness.clock.advance(by: 5)
    await harness.clock.advance(by: 15)
    await harness.clock.advance(by: 15)
    #expect(harness.host.currentActivity != nil)
  }

  @Test func aCandidateAtLaunchIsConfirmedToo() async throws {
    let harness = try ModelHarness(charger: Fixture.underpowered)
    harness.start()
    await settle()
    #expect(harness.clock.sleeperCount == 1)
    await harness.confirmCharger()
    #expect(harness.host.currentActivity?.content == .text("30 W charger"))
  }

  @Test func negotiatingAdaptersAndUnreadableRegistriesAreNotJudged() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = ChargerReading(
      isExternalConnected: true, ratedWatts: 0, batteryPowerWatts: -20, systemPowerInWatts: nil,
      isFullyCharged: false)
    harness.source.emit(.powerSourceChanged)
    harness.source.charger = nil
    harness.source.emit(.powerSourceChanged)
    await settle()
    #expect(harness.clock.sleeperCount == 0)
    await harness.clock.advance(by: 120)
    #expect(harness.host.published.isEmpty)
  }

  @Test func theAlertEndsWhenTheLoadNoLongerExceedsTheCharger() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.confirmCharger()
    #expect(harness.host.currentActivity != nil)

    harness.source.charger = Fixture.healthy
    harness.source.emit(.powerSourceChanged)
    #expect(harness.host.currentActivity == nil)
    #expect(harness.host.currentCommandKeys.isEmpty)
  }

  @Test func unpluggingTheAdapterEndsTheAlert() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.confirmCharger()

    harness.source.charger = Fixture.unplugged
    harness.source.emit(.powerSourceChanged)
    #expect(harness.host.currentActivity == nil)
  }

  @Test func replugWithinTheCooldownIsSilentAndAfterItAlertsAgain() async throws {
    var preferences = HardwareAlertsPreferences()
    preferences.cooldown = 600
    let harness = try ModelHarness(preferences: preferences)
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.confirmCharger()
    harness.source.charger = Fixture.unplugged
    harness.source.emit(.powerSourceChanged)

    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await settle()
    // Cooling down: no window is even opened.
    #expect(harness.clock.sleeperCount == 0)
    #expect(harness.host.published.count == 1)

    harness.source.charger = Fixture.unplugged
    harness.source.emit(.powerSourceChanged)
    await harness.clock.advance(by: 600)
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.confirmCharger()
    #expect(harness.host.published.count == 2)
  }

  @Test func aDismissedChargerAlertDoesNotReturnOnTheSameConnection() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.confirmCharger()
    harness.host.performCommand("dismiss-alert")
    #expect(harness.host.currentActivity == nil)

    harness.source.emit(.powerSourceChanged)
    await settle()
    #expect(harness.clock.sleeperCount == 0)
    await harness.clock.advance(by: 300)
    #expect(harness.host.published.count == 1)
  }

  @Test func chargerEventsAreIgnoredWhenTheChargerCheckIsOff() async throws {
    var preferences = HardwareAlertsPreferences()
    preferences.checksCharger = false
    let harness = try ModelHarness(preferences: preferences, charger: Fixture.underpowered)
    harness.start()
    harness.source.emit(.powerSourceChanged)
    await settle()
    #expect(harness.source.readCount == 0)
    #expect(harness.clock.sleeperCount == 0)
  }
}

@MainActor
struct HardwareAlertsPreferenceChangeTests {
  @Test func switchingTheChargerCheckOffRestartsTheSourceAndEndsItsAlert() async throws {
    let harness = try ModelHarness()
    harness.start()
    harness.source.charger = Fixture.underpowered
    harness.source.emit(.powerSourceChanged)
    await harness.confirmCharger()
    #expect(harness.host.currentActivity != nil)

    try harness.model.preferences.checksCharger = false
    #expect(harness.source.startCalls == [[.charger, .usb], [.usb]])
    #expect(harness.host.currentActivity == nil)
    #expect(harness.savedPreferences?.checksCharger == false)

    let reads = harness.source.readCount
    harness.source.emit(.powerSourceChanged)
    #expect(harness.source.readCount == reads)
  }

  @Test func switchingTheUSBCheckOffDropsPendingArrivalsAndItsAlerts() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed))
    harness.start()
    await harness.arrive(ssd(10, speed: .high))
    harness.source.emit(.usbArrived(Fixture.usb(11, speed: .full, vendor: 7, product: 7)))
    await settle()
    #expect(harness.clock.sleeperCount == 1)

    try harness.model.preferences.checksUSB = false
    await settle()
    #expect(harness.clock.sleeperCount == 0)
    #expect(harness.host.currentActivity == nil)
    #expect(harness.source.startCalls.last == [.charger])
  }

  @Test func switchingEverythingOffStopsTheSourceAndBackOnStartsItAgain() async throws {
    let harness = try ModelHarness()
    harness.start()
    let model = try harness.model
    model.preferences.checksCharger = false
    model.preferences.checksUSB = false
    #expect(!harness.source.isObserving)
    #expect(harness.source.startCalls == [[.charger, .usb], [.usb]])

    model.preferences.checksCharger = true
    #expect(harness.source.isObserving)
    #expect(harness.source.startCalls.last == [.charger])
  }

  @Test func turningTheChargerCheckOnReadsTheChargerOnce() async throws {
    var preferences = HardwareAlertsPreferences()
    preferences.checksCharger = false
    let harness = try ModelHarness(preferences: preferences, charger: Fixture.underpowered)
    harness.start()
    #expect(harness.source.readCount == 0)

    try harness.model.preferences.checksCharger = true
    #expect(harness.source.readCount == 1)
    await harness.confirmCharger()
    #expect(harness.host.currentActivity != nil)
  }

  @Test func theCooldownChangeAppliesImmediatelyWithoutRestartingTheSource() async throws {
    let harness = try ModelHarness(preferences: ModelHarness.knowing(.superSpeed, cooldown: 3_600))
    harness.start()
    await harness.arrive(ssd(10, speed: .high))
    harness.source.emit(.usbRemoved(entryID: 10))

    try harness.model.preferences.cooldown = 60
    #expect(harness.source.startCalls.count == 1)
    #expect(harness.savedPreferences?.cooldown == 60)

    await harness.clock.advance(by: 61)
    await harness.arrive(ssd(11, speed: .high))
    #expect(harness.host.published.count == 2)
  }

  @Test func settingsAreLoadedFromAndSavedToThePluginNamespace() async throws {
    var preferences = HardwareAlertsPreferences()
    preferences.cooldown = 1_800
    preferences.checksUSB = false
    let harness = try ModelHarness(preferences: preferences)
    harness.start()
    #expect(try harness.model.preferences == preferences)
    #expect(
      harness.store.storage.keys.contains("plugin.dev.notchhub.hardware-alerts.preferences"))
  }

  @Test func aCorruptStoredValueFallsBackToDefaults() async throws {
    let harness = try ModelHarness()
    harness.store.setData(
      Data("{not json".utf8), forKey: "plugin.dev.notchhub.hardware-alerts.preferences")
    harness.start()
    #expect(try harness.model.preferences == HardwareAlertsPreferences())
  }
}

@MainActor
struct HardwareAlertsHostIntegrationTests {
  @Test func theHostEnablesAndDisablesThePluginCleanly() async throws {
    let store = InMemoryStore()
    let hub = NotchHub(store: store)
    let source = FakeHardwareEventSource()
    let clock = ManualAlertClock()
    var preferences = HardwareAlertsPreferences()
    preferences.baselines.learn(key: ModelHarness.ssdKey, name: "Portable SSD", speed: .superSpeed)
    try store.setValue(
      preferences, forKey: "plugin.dev.notchhub.hardware-alerts.preferences")

    try hub.plugins.register(HardwareAlertsPlugin.self) {
      HardwareAlertsPlugin(source: source, clock: clock.alertClock)
    }
    hub.plugins.setEnabled(true, for: HardwareAlertsPlugin.manifest.id)
    #expect(source.startCalls == [[.charger, .usb]])

    source.emit(.usbArrived(ssd(10, speed: .high)))
    await clock.advance(by: 2)
    #expect(hub.activities.ranked.map(\.activity.key) == ["alert"])
    #expect(!hub.commands.search("dismiss hardware").isEmpty)

    let id = HardwareAlertsPlugin.manifest.id
    hub.plugins.setEnabled(false, for: id)
    #expect(!source.isObserving)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("dismiss hardware").isEmpty)

    source.emitLate(.usbArrived(ssd(11, speed: .high)))
    await clock.advance(by: 5)
    #expect(hub.activities.ranked.isEmpty)
  }
}
