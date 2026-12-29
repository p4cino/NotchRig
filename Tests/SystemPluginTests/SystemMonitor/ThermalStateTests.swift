import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginSystemMonitor

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

@MainActor
struct ThermalStateTests {
  private let store = InMemoryStore()
  private let hub: NotchHub
  private let provider = FakeMetricsProvider()
  private let time = ManualMonitorClock()
  private let thermal = FakeThermalStateMonitor()
  private let id = SystemMonitorPlugin.manifest.id

  init() {
    hub = NotchHub(store: store)
  }

  private func start(_ preferences: MonitorPreferences? = nil) async throws -> SystemMonitorModel {
    if let preferences {
      try store.setValue(preferences, forKey: "plugin.\(id).preferences")
    }
    try hub.plugins.register(SystemMonitorPlugin.self) { [provider, time, thermal] in
      SystemMonitorPlugin(provider: provider, clock: time.clock, thermalMonitor: thermal)
    }
    hub.plugins.setEnabled(true, for: id)
    await settle()
    let plugin = try #require(hub.plugins.activePlugin(id) as? SystemMonitorPlugin)
    return try #require(plugin.model)
  }

  private func preferences(
    enabled: Set<MonitorMetric>,
    sustained: Int = 60,
    thermalAlertEnabled: Bool = false
  ) -> MonitorPreferences {
    var prefs = MonitorPreferences()
    for metric in MonitorMetric.alertable {
      var rule = prefs.rule(for: metric)
      rule.isEnabled = enabled.contains(metric)
      rule.sustainedSeconds = sustained
      prefs.setRule(rule, for: metric)
    }
    prefs.thermalAlertEnabled = thermalAlertEnabled
    return prefs
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }
  private func activity(key: String) -> LiveActivity? {
    activities.first { $0.key == key }
  }
  private var commandKeys: Set<String> { Set(hub.commands.search("").map(\.id.key)) }

  // MARK: Enum & mapping

  @Test func thermalStateOrderingLabelsIconsAndElevation() {
    #expect(ThermalState.allCases == [.nominal, .fair, .serious, .critical])
    #expect(ThermalState.nominal.rawValue == 0)
    #expect(ThermalState.fair.rawValue == 1)
    #expect(ThermalState.serious.rawValue == 2)
    #expect(ThermalState.critical.rawValue == 3)
    #expect(ThermalState.nominal < .fair)
    #expect(ThermalState.fair < .serious)
    #expect(ThermalState.serious < .critical)

    #expect(ThermalState.nominal.label == "Nominal")
    #expect(ThermalState.fair.label == "Fair")
    #expect(ThermalState.serious.label == "Serious")
    #expect(ThermalState.critical.label == "Critical")

    #expect(ThermalState.nominal.systemImage == "thermometer.medium")
    #expect(ThermalState.fair.systemImage == "thermometer.medium")
    #expect(ThermalState.serious.systemImage == "thermometer.high")
    #expect(ThermalState.critical.systemImage == "thermometer.high")

    #expect(!ThermalState.nominal.isElevated)
    #expect(!ThermalState.fair.isElevated)
    #expect(ThermalState.serious.isElevated)
    #expect(ThermalState.critical.isElevated)
  }

  #if os(macOS)
    @Test func processInfoMappingCoversAllCases() {
      #expect(ProcessInfoThermalStateMonitor.map(.nominal) == .nominal)
      #expect(ProcessInfoThermalStateMonitor.map(.fair) == .fair)
      #expect(ProcessInfoThermalStateMonitor.map(.serious) == .serious)
      #expect(ProcessInfoThermalStateMonitor.map(.critical) == .critical)
    }
  #endif

  // MARK: Preferences

  @Test func thermalAlertDefaultsOffAndRoundTripsAndDecodesLegacyJSON() throws {
    let defaults = MonitorPreferences()
    #expect(!defaults.thermalAlertEnabled)

    var enabled = defaults
    enabled.thermalAlertEnabled = true
    let roundTripped = try JSONDecoder().decode(
      MonitorPreferences.self, from: JSONEncoder().encode(enabled))
    #expect(roundTripped.thermalAlertEnabled)

    let legacyJSON = """
      {"rules": {"cpu": {"isEnabled": true, "threshold": 90, "sustainedSeconds": 60}},
       "hysteresis": 5, "cooldownSeconds": 600}
      """
    let legacy = try JSONDecoder().decode(MonitorPreferences.self, from: Data(legacyJSON.utf8))
    #expect(!legacy.thermalAlertEnabled)

    let malformedJSON = """
      {"thermalAlertEnabled": "yes"}
      """
    let malformed = try JSONDecoder().decode(
      MonitorPreferences.self, from: Data(malformedJSON.utf8))
    #expect(!malformed.thermalAlertEnabled)
  }

  // MARK: Zero polling

  @Test func thermalAlertAloneDoesNotArmPollingOrTimers() async throws {
    let model = try await start(preferences(enabled: [], thermalAlertEnabled: true))
    #expect(thermal.startCount == 1)
    #expect(thermal.isObserving)
    #expect(provider.readCount == 0)
    #expect(time.sleeperCount == 0)

    await time.run(for: 60, step: 5)
    thermal.emit(.serious)
    thermal.emit(.critical)
    await time.run(for: 60, step: 5)

    #expect(model.thermalState == .critical)
    #expect(provider.readCount == 0)
    #expect(time.sleeperCount == 0)
    #expect(activity(key: SystemMonitorModel.thermalActivityKey)?.priority == .timeSensitive)
  }

  // MARK: Alert lifecycle

  @Test func thermalAlertRespectsOptInToggleAndPriorityLevels() async throws {
    let model = try await start(preferences(enabled: [], thermalAlertEnabled: false))
    thermal.emit(.serious)
    #expect(model.thermalState == .serious)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)

    thermal.emit(.critical)
    #expect(activities.isEmpty)

    model.preferences.thermalAlertEnabled = true
    let critical = try #require(activity(key: SystemMonitorModel.thermalActivityKey))
    #expect(critical.title == "Thermal Pressure")
    #expect(critical.systemImage == "thermometer.high")
    #expect(critical.content == .text("Thermal: Critical"))
    #expect(critical.priority == .timeSensitive)
    #expect(
      critical.action
        == LiveActivity.Action(
          title: "Dismiss", commandKey: SystemMonitorModel.dismissThermalCommandKey))
    #expect(commandKeys == [SystemMonitorModel.dismissThermalCommandKey])

    thermal.emit(.serious)
    let serious = try #require(activity(key: SystemMonitorModel.thermalActivityKey))
    #expect(serious.content == .text("Thermal: Serious"))
    #expect(serious.priority == .standard)

    thermal.emit(.fair)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)

    thermal.emit(.serious)
    #expect(activity(key: SystemMonitorModel.thermalActivityKey)?.priority == .standard)

    thermal.emit(.nominal)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
  }

  @Test func dismissingThermalAlertResurfacesOnCriticalOrAfterRecovery() async throws {
    let model = try await start(preferences(enabled: [], thermalAlertEnabled: true))
    thermal.emit(.serious)
    #expect(activity(key: SystemMonitorModel.thermalActivityKey) != nil)

    model.dismissThermalAlert()
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)

    // Duplicate emission at same level stays dismissed.
    thermal.emit(.serious)
    #expect(activities.isEmpty)

    // Escalation to critical re-surfaces immediately.
    thermal.emit(.critical)
    let critical = try #require(activity(key: SystemMonitorModel.thermalActivityKey))
    #expect(critical.priority == .timeSensitive)
    #expect(commandKeys == [SystemMonitorModel.dismissThermalCommandKey])

    // Dismissing critical stays hidden even when dropping back to serious.
    let item = try #require(
      hub.activities.ranked.first { $0.activity.key == SystemMonitorModel.thermalActivityKey })
    #expect(hub.performAction(of: item))
    #expect(activities.isEmpty)
    thermal.emit(.serious)
    #expect(activities.isEmpty)

    // Clearing to nominal resets dismissal so a new serious event alerts again.
    thermal.emit(.nominal)
    thermal.emit(.serious)
    #expect(
      activity(key: SystemMonitorModel.thermalActivityKey)?.content == .text("Thermal: Serious"))
    #expect(commandKeys == [SystemMonitorModel.dismissThermalCommandKey])
  }

  @Test func disablingThermalAlertResetsDismissalAndEndsActivity() async throws {
    let model = try await start(preferences(enabled: [], thermalAlertEnabled: true))
    thermal.emit(.serious)
    model.dismissThermalAlert()
    #expect(activities.isEmpty)

    model.preferences.thermalAlertEnabled = false
    model.preferences.thermalAlertEnabled = true
    #expect(
      activity(key: SystemMonitorModel.thermalActivityKey)?.content == .text("Thermal: Serious"))

    model.preferences.thermalAlertEnabled = false
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
  }

  // MARK: Coexistence

  @Test func overloadAndThermalAlertsAndCommandsCoexistIndependently() async throws {
    provider.cpuPercent = 95
    var prefs = preferences(enabled: [.cpu], sustained: 10, thermalAlertEnabled: true)
    prefs.cooldownSeconds = 60
    let model = try await start(prefs)
    await time.run(for: 20, step: 5)
    thermal.emit(.serious)

    #expect(activity(key: SystemMonitorModel.activityKey)?.content == .text("CPU 95%"))
    #expect(
      activity(key: SystemMonitorModel.thermalActivityKey)?.content == .text("Thermal: Serious"))
    #expect(
      commandKeys
        == [SystemMonitorModel.dismissCommandKey, SystemMonitorModel.dismissThermalCommandKey])

    // Dismissing CPU overload leaves thermal alert and its command intact.
    model.dismissOverload()
    #expect(activity(key: SystemMonitorModel.activityKey) == nil)
    #expect(
      activity(key: SystemMonitorModel.thermalActivityKey)?.content == .text("Thermal: Serious"))
    #expect(commandKeys == [SystemMonitorModel.dismissThermalCommandKey])

    // Bring CPU overload back, then dismiss thermal alert: CPU alert and command stay intact.
    provider.cpuPercent = 10
    await time.run(for: 10, step: 5)
    provider.cpuPercent = 95
    await time.run(for: 80, step: 5)
    #expect(activity(key: SystemMonitorModel.activityKey) != nil)
    #expect(
      commandKeys
        == [SystemMonitorModel.dismissCommandKey, SystemMonitorModel.dismissThermalCommandKey])

    model.dismissThermalAlert()
    #expect(activity(key: SystemMonitorModel.thermalActivityKey) == nil)
    #expect(activity(key: SystemMonitorModel.activityKey) != nil)
    #expect(commandKeys == [SystemMonitorModel.dismissCommandKey])
  }

  // MARK: Teardown

  @Test func stopStopsThermalMonitorSynchronouslyAndIgnoresLateEmissions() async throws {
    let model = try await start(preferences(enabled: [], thermalAlertEnabled: true))
    thermal.emit(.critical)
    #expect(activity(key: SystemMonitorModel.thermalActivityKey) != nil)
    #expect(commandKeys == [SystemMonitorModel.dismissThermalCommandKey])

    model.stop()
    #expect(thermal.stopCount == 1)
    #expect(!thermal.isObserving)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)

    // Both normal and late callback emissions are ignored after stop().
    thermal.emit(.critical)
    thermal.emitLate(.critical)
    model.dismissThermalAlert()
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
  }

  // MARK: Layout bounds

  #if os(macOS)
    @Test func systemMonitorViewFitsWithinNotchCardBounds() async throws {
      let model = try await start(preferences(enabled: [], thermalAlertEnabled: true))
      thermal.emit(.critical)
      let bounds = CGSize(width: 608, height: 192)
      let size = NSHostingController(rootView: SystemMonitorView(model: model))
        .sizeThatFits(in: bounds)
      #expect(size.width <= 608.5)
      #expect(size.height <= 192.5)
    }
  #endif
}
