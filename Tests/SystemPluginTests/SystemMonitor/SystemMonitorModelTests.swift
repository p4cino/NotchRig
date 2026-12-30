import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginSystemMonitor

@MainActor
struct SystemMonitorModelTests {
  private let store = InMemoryStore()
  private let hub: NotchRig
  private let provider = FakeMetricsProvider()
  private let time = ManualMonitorClock()
  private let id = SystemMonitorPlugin.manifest.id
  private let dismissCommand = "dismiss-overload"

  init() {
    hub = NotchRig(store: store)
  }

  /// Registers the plugin after storing `preferences`, which defaults to the shipped ones.
  private func start(_ preferences: MonitorPreferences? = nil) async throws -> SystemMonitorModel {
    if let preferences {
      try store.setValue(preferences, forKey: "plugin.\(id).preferences")
    }
    try hub.plugins.register(SystemMonitorPlugin.self) { [provider, time] in
      SystemMonitorPlugin(provider: provider, clock: time.clock)
    }
    hub.plugins.setEnabled(true, for: id)
    await settle()
    return try activeModel()
  }

  private func activeModel() throws -> SystemMonitorModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? SystemMonitorPlugin)
    return try #require(plugin.model)
  }

  private func preferences(
    enabled: Set<MonitorMetric>, sustained: Int = 60
  ) -> MonitorPreferences {
    var preferences = MonitorPreferences()
    for metric in MonitorMetric.alertable {
      var rule = preferences.rule(for: metric)
      rule.isEnabled = enabled.contains(metric)
      rule.sustainedSeconds = sustained
      preferences.setRule(rule, for: metric)
    }
    return preferences
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }
  private var commandKeys: Set<String> { Set(hub.commands.search("").map(\.id.key)) }

  // MARK: Manifest

  @Test func manifestIsDisabledByDefaultAndNeedsNoPermission() {
    let manifest = SystemMonitorPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchrig.system-monitor"))
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .system)
    #expect(manifest.permissions.isEmpty)
    #expect(manifest.category == .system)
  }

  // MARK: Idle cost

  @Test func startingWithoutAnyRuleDoesNoWork() async throws {
    _ = try await start(preferences(enabled: []))
    #expect(provider.readCount == 0)
    #expect(time.sleeperCount == 0)
    await time.run(for: 60, step: 5)
    #expect(provider.readCount == 0)
    #expect(activities.isEmpty)
  }

  @Test func defaultPreferencesRunOnlyTheCPURuleLoopEveryFiveSeconds() async throws {
    _ = try await start()
    #expect(provider.requests == [[.cpu]])
    #expect(time.sleeperCount == 1)

    await time.run(for: 4)
    #expect(provider.readCount == 1)
    await time.advance(by: 1)
    #expect(provider.requests == [[.cpu], [.cpu]])
    await time.run(for: 10, step: 5)
    #expect(provider.readCount == 4)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
  }

  @Test func onlyEnabledMetricsAreReadInTheBackground() async throws {
    _ = try await start(preferences(enabled: [.memory, .disk]))
    await time.run(for: 10, step: 5)
    #expect(provider.requests.allSatisfy { $0 == [.memory, .disk] })
    #expect(provider.readCount == 3)
  }

  // MARK: View visibility

  @Test func theViewSwitchesToOneSecondSamplingOfEverythingAndBack() async throws {
    let model = try await start()
    #expect(provider.readCount == 1)

    let view = UUID()
    model.viewDidAppear(view)
    await settle()
    #expect(provider.requests.last == Set(MonitorMetric.allCases))
    #expect(provider.readCount == 2)

    await time.run(for: 3)
    #expect(provider.readCount == 5)

    model.viewDidDisappear(view)
    await settle()
    // Back to the background loop: an immediate read of the armed metric, then every 5 s.
    #expect(provider.requests.last == [.cpu])
    let readsAfterHiding = provider.readCount
    await time.run(for: 4)
    #expect(provider.readCount == readsAfterHiding)
    await time.advance(by: 1)
    #expect(provider.readCount == readsAfterHiding + 1)
    #expect(time.sleeperCount == 1)
  }

  @Test func theViewStopsAllSamplingWhenNoRuleIsEnabled() async throws {
    let model = try await start(preferences(enabled: []))
    let view = UUID()
    model.viewDidAppear(view)
    await time.run(for: 2)
    #expect(provider.readCount == 3)

    model.viewDidDisappear(view)
    await settle()
    let reads = provider.readCount
    await time.run(for: 30, step: 5)
    #expect(provider.readCount == reads)
    #expect(time.sleeperCount == 0)
  }

  @Test func overlappingViewIdentitiesKeepTheFastLoopUntilTheLastOneIsGone() async throws {
    let model = try await start(preferences(enabled: []))
    let (old, new) = (UUID(), UUID())
    model.viewDidAppear(old)
    model.viewDidAppear(new)
    // SwiftUI may show the replacement before the old view disappears.
    model.viewDidDisappear(old)
    await settle()
    let reads = provider.readCount
    await time.run(for: 2)
    #expect(provider.readCount == reads + 2)

    model.viewDidDisappear(old)  // idempotent
    await time.advance(by: 1)
    #expect(provider.readCount == reads + 3)

    model.viewDidDisappear(new)
    await settle()
    await time.run(for: 5)
    #expect(provider.readCount == reads + 3)
  }

  @Test func repeatedAppearOfTheSameViewDoesNotRestartTheLoop() async throws {
    let model = try await start(preferences(enabled: []))
    let view = UUID()
    model.viewDidAppear(view)
    model.viewDidAppear(view)
    await settle()
    #expect(provider.readCount == 1)
    #expect(time.sleeperCount == 1)
  }

  @Test func historyIsRecordedOnlyWhileTheViewIsVisibleAndRestartsEachVisit() async throws {
    let model = try await start()
    await time.run(for: 20, step: 5)
    #expect(model.cpuHistory.isEmpty)

    let view = UUID()
    provider.cpuPercent = 25
    model.viewDidAppear(view)
    await time.run(for: 5)
    #expect(model.cpuHistory.values == Array(repeating: 25, count: 5))
    #expect(model.memoryHistory.count == 6)
    #expect(model.sample.cpu == .value(25))

    model.viewDidDisappear(view)
    await time.run(for: 10, step: 5)
    #expect(model.cpuHistory.count == 5)

    model.viewDidAppear(view)
    await settle()
    // A new visit never mixes one-second and five-second spacing.
    #expect(model.cpuHistory.count <= 1)
  }

  @Test func historyKeepsOnlyTheLastMinute() async throws {
    let model = try await start(preferences(enabled: []))
    model.viewDidAppear(UUID())
    await time.run(for: 90)
    #expect(model.memoryHistory.count == SystemMonitorModel.historyCapacity)
  }

  @Test func anUnavailableGPUShowsAsUnavailableAndNeverAlerts() async throws {
    var enabled = preferences(enabled: [.gpu])
    var rule = enabled.rule(for: .gpu)
    rule.threshold = 50
    rule.sustainedSeconds = 10
    enabled.setRule(rule, for: .gpu)
    provider.gpuPercent = nil
    let model = try await start(enabled)
    model.viewDidAppear(UUID())
    await time.run(for: 30)
    #expect(model.sample.gpu == .unavailable)
    #expect(activities.isEmpty)
  }

  // MARK: Overload alerts

  @Test func aSustainedOverloadRaisesTheLiveActivityOnTime() async throws {
    provider.cpuPercent = 95
    _ = try await start()
    // The first read only seeds the counters; the streak starts with the second one at t = 5.
    await time.run(for: 5 + 55, step: 5)
    #expect(activities.isEmpty)
    await time.run(for: 4, step: 4)
    #expect(activities.isEmpty)
    await time.advance(by: 1)

    let activity = try #require(activities.first)
    #expect(activity.key == "overload")
    #expect(activity.content == .text("CPU 95%"))
    #expect(activity.systemImage == "cpu")
    #expect(activity.priority == .standard)
    #expect(activity.action == LiveActivity.Action(title: "Dismiss", commandKey: dismissCommand))
    #expect(commandKeys == [dismissCommand])
  }

  @Test func theActivityIsPublishedOnceNotOnEverySample() async throws {
    provider.cpuPercent = 95
    _ = try await start()
    await time.run(for: 65, step: 5)
    let published = try #require(activities.first)
    provider.cpuPercent = 99
    await time.run(for: 60, step: 5)
    // The text is fixed at raise time.
    #expect(activities.first == published)
  }

  @Test func theOverloadClearsOnlyBelowTheHysteresisBand() async throws {
    provider.cpuPercent = 95
    _ = try await start()
    await time.run(for: 65, step: 5)
    #expect(activities.count == 1)

    provider.cpuPercent = 86
    await time.run(for: 20, step: 5)
    #expect(activities.count == 1)

    provider.cpuPercent = 84
    await time.run(for: 5, step: 5)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
  }

  @Test func dismissingHidesTheActivityUntilTheMetricClearsAndRaisesAgain() async throws {
    provider.cpuPercent = 95
    var prefs = preferences(enabled: [.cpu], sustained: 10)
    prefs.cooldownSeconds = 60
    _ = try await start(prefs)
    await time.run(for: 20, step: 5)
    #expect(activities.count == 1)

    let command = try #require(hub.commands.search("dismiss").first)
    #expect(hub.commands.perform(command.id))
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)

    // Still overloaded: it stays dismissed.
    await time.run(for: 30, step: 5)
    #expect(activities.isEmpty)

    provider.cpuPercent = 10
    await time.run(for: 10, step: 5)
    provider.cpuPercent = 95
    await time.run(for: 80, step: 5)
    #expect(activities.first?.content == .text("CPU 95%"))
    #expect(commandKeys == [dismissCommand])
  }

  @Test func theActivityActionDismissesToo() async throws {
    provider.cpuPercent = 95
    _ = try await start(preferences(enabled: [.cpu], sustained: 10))
    await time.run(for: 20, step: 5)
    let item = try #require(hub.activities.ranked.first)
    #expect(hub.performAction(of: item))
    #expect(activities.isEmpty)
  }

  @Test func severalOverloadedMetricsShareOneActivityWorstFirst() async throws {
    provider.cpuPercent = 93
    provider.memoryPercent = 97
    _ = try await start(preferences(enabled: [.cpu, .memory], sustained: 10))
    await time.run(for: 20, step: 5)
    let activity = try #require(activities.first)
    #expect(activities.count == 1)
    #expect(activity.content == .text("RAM +1"))
    #expect(activity.systemImage == "memorychip")

    // One clears: the remaining one is shown alone.
    provider.memoryPercent = 20
    await time.run(for: 5, step: 5)
    #expect(activities.first?.content == .text("CPU 93%"))
  }

  @Test func aSampleGapDropsAStreakFromBeforeTheSleep() async throws {
    provider.cpuPercent = 95
    _ = try await start()
    await time.run(for: 30, step: 5)
    #expect(activities.isEmpty)

    await time.advance(by: 3_600)  // the Mac slept
    await time.run(for: 5, step: 5)
    // The streak restarts: nothing is raised until a full 60 s of new samples.
    await time.run(for: 55, step: 5)
    #expect(activities.isEmpty)
    await time.run(for: 15, step: 5)
    #expect(activities.count == 1)
  }

  @Test func aPendingStreakSurvivesViewToggleAndPreferenceChange() async throws {
    provider.cpuPercent = 95
    let model = try await start()
    await time.run(for: 5)  // the first reading that is not seeding arrives at t = 5
    await time.run(for: 25, step: 5)
    #expect(activities.isEmpty)

    let view = UUID()
    model.viewDidAppear(view)
    await time.run(for: 10)
    model.viewDidDisappear(view)
    await time.run(for: 5, step: 5)

    var changed = model.preferences
    var memory = changed.rule(for: .memory)
    memory.isEnabled = true
    changed.setRule(memory, for: .memory)
    model.preferences = changed
    await time.run(for: 10, step: 5)
    #expect(activities.isEmpty)

    // 60 s after the streak began at t = 5.
    await time.run(for: 9, step: 3)
    #expect(activities.isEmpty)
    await time.run(for: 6, step: 3)
    #expect(activities.first?.content == .text("CPU 95%"))
  }

  @Test func disablingTheRuleOfAnActiveAlertClearsIt() async throws {
    provider.cpuPercent = 95
    let model = try await start(preferences(enabled: [.cpu], sustained: 10))
    await time.run(for: 20, step: 5)
    #expect(activities.count == 1)

    model.preferences = preferences(enabled: [], sustained: 10)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
    await settle()
    #expect(time.sleeperCount == 0)
  }

  @Test func theCooldownSuppressesAFlappingMetric() async throws {
    var prefs = preferences(enabled: [.cpu], sustained: 10)
    prefs.cooldownSeconds = 600
    provider.cpuPercent = 95
    _ = try await start(prefs)
    await time.run(for: 20, step: 5)
    #expect(activities.count == 1)

    provider.cpuPercent = 10
    await time.run(for: 5, step: 5)
    #expect(activities.isEmpty)

    provider.cpuPercent = 95
    await time.run(for: 300, step: 5)
    #expect(activities.isEmpty)
    await time.run(for: 320, step: 5)
    #expect(activities.count == 1)
  }

  // MARK: Preferences

  @Test func preferencesPersistAcrossDisableAndEnable() async throws {
    let model = try await start()
    var changed = model.preferences
    changed.setRule(AlertRule(isEnabled: true, threshold: 70, sustainedSeconds: 120), for: .disk)
    changed.hysteresis = 9
    model.preferences = changed

    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    await settle()
    #expect(try activeModel().preferences == changed)
  }

  @Test func changingARuleToArmANewMetricRestartsTheLoopWithIt() async throws {
    let model = try await start()
    #expect(provider.requests == [[.cpu]])
    model.preferences.setRule(
      AlertRule(isEnabled: true, threshold: 90, sustainedSeconds: 60), for: .disk)
    await settle()
    #expect(provider.requests.last == [.cpu, .disk])
    #expect(time.sleeperCount == 1)
  }

  @Test func changingOnlyAThresholdDoesNotRestartTheLoop() async throws {
    let model = try await start()
    model.preferences.setRule(
      AlertRule(isEnabled: true, threshold: 75, sustainedSeconds: 60), for: .cpu)
    await settle()
    #expect(provider.readCount == 1)
    #expect(time.sleeperCount == 1)
  }

  // MARK: Stopping

  @Test func stopLeavesNoSleeperAndNothingArrivesAfterwards() async throws {
    provider.cpuPercent = 95
    let model = try await start(preferences(enabled: [.cpu], sustained: 10))
    model.viewDidAppear(UUID())
    await time.run(for: 12)
    #expect(time.sleeperCount == 1)
    let reads = provider.readCount

    hub.plugins.setEnabled(false, for: id)
    await settle()
    #expect(time.sleeperCount == 0)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)

    // A stale loop or view callback must not read, publish or restart anything.
    await time.run(for: 120, step: 5)
    model.viewDidAppear(UUID())
    model.viewDidDisappear(UUID())
    model.dismissOverload()
    await time.run(for: 30)
    #expect(provider.readCount == reads)
    #expect(time.sleeperCount == 0)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
  }

  @Test func stopEndsARaisedActivity() async throws {
    provider.cpuPercent = 95
    _ = try await start(preferences(enabled: [.cpu], sustained: 10))
    await time.run(for: 20, step: 5)
    #expect(activities.count == 1)

    hub.plugins.setEnabled(false, for: id)
    #expect(activities.isEmpty)
    #expect(commandKeys.isEmpty)
  }

  @Test func stopIsIdempotentAndSynchronous() async throws {
    let model = try await start()
    model.stop()
    model.stop()
    // Nothing sleeps once stop() returned, even before the cancelled task had a chance to run.
    await settle()
    #expect(time.sleeperCount == 0)
    let reads = provider.readCount
    await time.run(for: 30, step: 5)
    #expect(provider.readCount == reads)
  }

  @Test func aDisabledPluginNeverCreatesTheProviderWork() async throws {
    hub.settings.values = try JSONDecoder().decode(
      NotchSettings.Values.self, from: Data(#"{"pluginOverrides": {"\#(id)": false}}"#.utf8))
    try hub.plugins.register(SystemMonitorPlugin.self) { [provider, time] in
      SystemMonitorPlugin(provider: provider, clock: time.clock)
    }
    await settle()
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(provider.readCount == 0)
    #expect(time.sleeperCount == 0)
  }
}
