import Foundation
import NotchCore
import NotchPluginSDK
import Testing

@testable import PluginNotifications

@Suite("NotificationsLifecycle")
@MainActor
struct NotificationsLifecycleTests {
  private let id = NotificationsPlugin.manifest.id

  private func makeItem(_ itemID: String, bundleID: String = "com.apple.mail", offset: TimeInterval)
    -> NotificationItem
  {
    NotificationItem(
      id: itemID,
      bundleID: bundleID,
      appName: "Mail",
      title: "Subject \(itemID)",
      body: "Message body \(itemID)",
      receivedAt: Date(timeIntervalSince1970: 1_767_000_000 + offset)
    )
  }

  private func activeModel(in hub: NotchHub) throws -> NotificationsModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? NotificationsPlugin)
    return try #require(plugin.model)
  }

  @Test func defaultPluginHasZeroPermissionsAndNoMockFeed() throws {
    #expect(NotificationsPlugin.manifest.isEnabledByDefault)
    #expect(NotificationsPlugin.manifest.category == .communication)
    #expect(NotificationsPlugin.manifest.permissions.isEmpty)

    let hub = NotchHub(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) { NotificationsPlugin() }

    let model = try activeModel(in: hub)
    #expect(model.items.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
  }

  @Test func disabledPluginNeverCreatesOrStartsIngestor() throws {
    let store = InMemoryStore()
    let hub = NotchHub(store: store)
    var factoryCalls = 0
    let ingestor = NotificationsFakeIngestor()

    try hub.plugins.register(NotificationsPlugin.self) {
      factoryCalls += 1
      return NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: NotificationsManualClock().notificationClock
      )
    }
    #expect(factoryCalls == 1)

    hub.plugins.setEnabled(false, for: id)
    #expect(ingestor.stopCount == 1)
    #expect(!ingestor.isStarted)
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)

    // Registering when already disabled must never instantiate the plugin.
    let disabledHub = NotchHub(store: store)
    var disabledFactoryCalls = 0
    let disabledIngestor = NotificationsFakeIngestor()
    try disabledHub.plugins.register(NotificationsPlugin.self) {
      disabledFactoryCalls += 1
      return NotificationsPlugin(
        ingestorFactory: { disabledIngestor },
        clock: NotificationsManualClock().notificationClock
      )
    }
    #expect(disabledFactoryCalls == 0)
    #expect(disabledIngestor.startCount == 0)
  }

  @Test func liveActivityPublishesAndAutoExpiresWithManualClock() async throws {
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchHub(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }

    let model = try activeModel(in: hub)
    model.settings.liveActivityDurationSeconds = 6
    ingestor.emit(makeItem("n1", offset: 1))
    await settle()

    #expect(model.items.count == 1)
    #expect(hub.activities.ranked.count == 1)
    #expect(hub.activities.ranked.first?.activity.title == "Mail")
    #expect(hub.activities.ranked.first?.activity.content == .text("Subject n1"))
    #expect(clock.sleeperCount == 1)

    // Second unread replaces activity in place with single sleeping task.
    ingestor.emit(makeItem("n2", offset: 2))
    await settle()
    #expect(hub.activities.ranked.count == 1)
    #expect(hub.activities.ranked.first?.activity.title == "Mail (2)")
    #expect(hub.activities.ranked.first?.activity.content == .text("Subject n2"))
    #expect(clock.sleeperCount == 1)

    await clock.advance(by: 5)
    #expect(hub.activities.ranked.count == 1)

    await clock.advance(by: 1)
    #expect(hub.activities.ranked.isEmpty)
    #expect(model.activeActivityID == nil)
    #expect(clock.sleeperCount == 0)
    // Queue retains items even after transient Live Activity expires.
    #expect(model.items.count == 2)
  }

  @Test func liveActivityDisabledSettingSuppressesAndEndsActiveActivity() async throws {
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchHub(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }

    let model = try activeModel(in: hub)
    ingestor.emit(makeItem("n1", offset: 1))
    await settle()
    #expect(hub.activities.ranked.count == 1)

    model.settings.liveActivityEnabled = false
    await settle()
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)

    ingestor.emit(makeItem("n2", offset: 2))
    await settle()
    #expect(model.items.count == 2)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func focusSuppressionAndCoreFocusFilterPolicyWorkTogether() async throws {
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    var suppressed = true
    let hub = NotchHub(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock,
        isFocusSuppressed: { suppressed }
      )
    }

    let model = try activeModel(in: hub)
    ingestor.emit(makeItem("n1", offset: 1))
    await settle()
    #expect(model.items.count == 1)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)

    // Unsuppress hook and verify NotchCore FocusFilterPolicy hides .communication category.
    suppressed = false
    ingestor.emit(makeItem("n2", offset: 2))
    await settle()
    #expect(hub.activities.ranked.count == 1)

    hub.focusPolicy = FocusFilterPolicy(hiddenCategories: [.communication])
    #expect(hub.activities.ranked.isEmpty)
    #expect(!hub.focusPolicy.allows(NotificationsPlugin.manifest))

    hub.focusPolicy = .unrestricted
    #expect(hub.activities.ranked.count == 1)
  }

  @Test func filteringAndCommandsPersistAndClearOnStop() async throws {
    let store = InMemoryStore()
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchHub(store: store)
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }

    let model = try activeModel(in: hub)
    model.setFilterMode(.allowList)
    model.addBundleID("  COM.APPLE.MAIL ", to: .allowList)

    ingestor.emit(makeItem("blocked", bundleID: "com.example.noisy", offset: 1))
    ingestor.emit(makeItem("allowed", bundleID: "com.apple.mail", offset: 2))
    await settle()

    #expect(model.items.map(\.id) == ["allowed"])
    let commandKeys = Set(hub.commands.search("").map(\.id.key))
    #expect(
      commandKeys == [
        NotificationsModel.markAllReadCommandKey,
        NotificationsModel.dismissAllCommandKey,
      ]
    )

    // Execute mark-all-read command through CommandPaletteRegistry.
    #expect(
      hub.commands.perform(
        ContributionID(plugin: id, key: NotificationsModel.markAllReadCommandKey))
    )
    #expect(model.unreadCount == 0)
    #expect(hub.activities.ranked.isEmpty)

    // Disable & verify full teardown + late callback rejection.
    hub.plugins.setEnabled(false, for: id)
    await settle()
    #expect(model.isStopped)
    #expect(ingestor.stopCount == 1)
    #expect(clock.sleeperCount == 0)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)

    ingestor.emit(makeItem("late", bundleID: "com.apple.mail", offset: 3))
    await settle()
    #expect(model.items.map(\.id) == ["allowed"])

    // Re-enable and verify persisted filter policy loaded from KeyValueStore.
    let reloadedIngestor = NotificationsFakeIngestor()
    let reloadedHub = NotchHub(store: store)
    try reloadedHub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { reloadedIngestor },
        clock: NotificationsManualClock().notificationClock
      )
    }
    #expect(reloadedHub.plugins.activePlugin(id) == nil)
    reloadedHub.plugins.setEnabled(true, for: id)
    let reloadedModel = try activeModel(in: reloadedHub)
    #expect(reloadedModel.settings.filterPolicy.mode == .allowList)
    #expect(reloadedModel.settings.filterPolicy.allowList == ["com.apple.mail"])
  }

  @Test func stopCancelsPendingExpiryTaskAndEndsActivity() async throws {
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchHub(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }

    let model = try activeModel(in: hub)
    ingestor.emit(makeItem("n1", offset: 1))
    await settle()
    #expect(clock.sleeperCount == 1)
    #expect(hub.activities.ranked.count == 1)

    hub.plugins.setEnabled(false, for: id)
    await settle()

    #expect(model.isStopped)
    #expect(ingestor.stopCount == 1)
    #expect(clock.sleeperCount == 0)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)

    // Advancing clock after stop must not crash or republish anything.
    await clock.advance(by: 60)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func dismissAllCommandClearsQueueAndActivity() async throws {
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchHub(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }

    let model = try activeModel(in: hub)
    ingestor.emit(makeItem("n1", offset: 1))
    ingestor.emit(makeItem("n2", offset: 2))
    await settle()
    #expect(model.items.count == 2)
    #expect(hub.activities.ranked.count == 1)

    #expect(
      hub.commands.perform(ContributionID(plugin: id, key: NotificationsModel.dismissAllCommandKey))
    )
    await settle()
    #expect(model.items.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    #expect(clock.sleeperCount == 0)
  }
}
