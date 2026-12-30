import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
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

  private func activeModel(in hub: NotchRig) throws -> NotificationsModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? NotificationsPlugin)
    return try #require(plugin.model)
  }

  @Test func defaultPluginHasZeroPermissionsAndNoMockFeed() throws {
    #expect(!NotificationsPlugin.manifest.isEnabledByDefault)
    #expect(NotificationsPlugin.manifest.category == .communication)
    #expect(NotificationsPlugin.manifest.permissions.isEmpty)

    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) { NotificationsPlugin() }
    #expect(hub.plugins.activePlugin(id) == nil)

    hub.plugins.setEnabled(true, for: id)
    let model = try activeModel(in: hub)
    #expect(model.items.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
  }

  @Test func disabledPluginNeverCreatesOrStartsIngestor() throws {
    let store = InMemoryStore()
    let hub = NotchRig(store: store)
    var factoryCalls = 0
    let ingestor = NotificationsFakeIngestor()

    try hub.plugins.register(NotificationsPlugin.self) {
      factoryCalls += 1
      return NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: NotificationsManualClock().notificationClock
      )
    }
    #expect(factoryCalls == 0)
    #expect(hub.plugins.activePlugin(id) == nil)

    hub.plugins.setEnabled(true, for: id)
    #expect(factoryCalls == 1)
    #expect(ingestor.isStarted)

    hub.plugins.setEnabled(false, for: id)
    #expect(ingestor.stopCount == 1)
    #expect(!ingestor.isStarted)
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)

    // Registering when already disabled must never instantiate the plugin.
    let disabledHub = NotchRig(store: store)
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
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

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
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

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
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock,
        isFocusSuppressed: { suppressed }
      )
    }
    hub.plugins.setEnabled(true, for: id)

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

  @Test func publicFocusSuppressedInitFollowsHubFocusPolicy() async throws {
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) { [weak hub] in
      NotificationsPlugin {
        guard let hub else { return false }
        return !hub.focusPolicy.allows(NotificationsPlugin.manifest)
      }
    }
    hub.plugins.setEnabled(true, for: id)
    let model = try activeModel(in: hub)
    defer { model.stop() }

    // Hidden category suppresses Live Activity publishing while still queuing the item.
    hub.focusPolicy = FocusFilterPolicy(hiddenCategories: [.communication])
    #expect(model.ingest(makeItem("hidden-cat", offset: 1)))
    #expect(model.items.count == 1)
    #expect(model.activeActivityID == nil)
    #expect(hub.activities.ranked.isEmpty)

    // Hidden plugin ID also suppresses Live Activity publishing.
    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [id])
    #expect(model.ingest(makeItem("hidden-id", offset: 2)))
    #expect(model.items.count == 2)
    #expect(model.activeActivityID == nil)
    #expect(hub.activities.ranked.isEmpty)

    // Unrestricted policy allows Live Activity publishing again.
    hub.focusPolicy = .unrestricted
    #expect(model.ingest(makeItem("allowed", offset: 3)))
    #expect(model.items.count == 3)
    #expect(model.activeActivityID == "allowed")
    #expect(hub.activities.ranked.count == 1)
  }

  @Test func filteringAndCommandsPersistAndClearOnStop() async throws {
    let store = InMemoryStore()
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchRig(store: store)
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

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
    let reloadedHub = NotchRig(store: store)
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
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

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
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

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

  @Test func simultaneousOutOfRangeNormalizationAndDisableEndsLiveActivity() async throws {
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

    let model = try activeModel(in: hub)
    ingestor.emit(makeItem("n1", offset: 1))
    await settle()
    #expect(hub.activities.ranked.count == 1)
    #expect(clock.sleeperCount == 1)

    // Assign both an out-of-range queue size / duration and liveActivityEnabled: false at once.
    var updated = model.settings
    updated.maxQueueSize = 1
    updated.liveActivityDurationSeconds = 999
    updated.liveActivityEnabled = false
    model.settings = updated
    await settle()

    #expect(model.settings.maxQueueSize == NotificationQueue.capacityRange.lowerBound)
    #expect(
      model.settings.liveActivityDurationSeconds
        == NotificationsSettings.liveActivityDurationRange.upperBound
    )
    #expect(!model.settings.liveActivityEnabled)
    #expect(model.activeActivityID == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func settingsNormalizationHandlesNonFiniteOutOfRangeAndMissingKeys() throws {
    let clamped = NotificationsSettings(
      maxQueueSize: -10,
      liveActivityDurationSeconds: .nan
    )
    #expect(clamped.maxQueueSize == NotificationQueue.capacityRange.lowerBound)
    #expect(
      clamped.liveActivityDurationSeconds
        == NotificationsSettings.defaultLiveActivityDurationSeconds
    )

    let infinite = NotificationsSettings(
      maxQueueSize: 9999,
      liveActivityDurationSeconds: .infinity
    )
    #expect(infinite.maxQueueSize == NotificationQueue.capacityRange.upperBound)
    #expect(
      infinite.liveActivityDurationSeconds
        == NotificationsSettings.defaultLiveActivityDurationSeconds
    )

    let decoded = try JSONDecoder().decode(NotificationsSettings.self, from: Data("{}".utf8))
    #expect(decoded == NotificationsSettings())

    let outOfRangeJSON = """
      {"maxQueueSize":999,"liveActivityDurationSeconds":1}
      """
    let decodedClamped = try JSONDecoder().decode(
      NotificationsSettings.self,
      from: Data(outOfRangeJSON.utf8)
    )
    #expect(decodedClamped.maxQueueSize == NotificationQueue.capacityRange.upperBound)
    #expect(
      decodedClamped.liveActivityDurationSeconds
        == NotificationsSettings.liveActivityDurationRange.lowerBound
    )
  }

  @Test func shrinkingQueueSizeEvictsActiveActivityAndEndsIt() async throws {
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

    let model = try activeModel(in: hub)
    model.settings.maxQueueSize = 10

    // Publish an older unread notification so it becomes the active Live Activity.
    ingestor.emit(makeItem("active-oldest", offset: 1))
    await settle()
    #expect(model.activeActivityID == "active-oldest")
    #expect(hub.activities.ranked.count == 1)

    // Add 5 newer already-read items (active-oldest stays active because none are unread).
    for offset in 2...6 {
      ingestor.emit(
        NotificationItem(
          id: "read-\(offset)",
          bundleID: "com.apple.mail",
          appName: "Mail",
          title: "Read \(offset)",
          body: "",
          receivedAt: Date(timeIntervalSince1970: 1_767_000_000 + Double(offset)),
          isRead: true
        )
      )
    }
    await settle()
    #expect(model.items.count == 6)
    #expect(model.activeActivityID == "active-oldest")

    // Shrinking maxQueueSize to 5 evicts active-oldest and must end its Live Activity.
    model.settings.maxQueueSize = 5
    await settle()
    #expect(model.items.count == 5)
    #expect(!model.items.contains { $0.id == "active-oldest" })
    #expect(model.activeActivityID == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func dismissAndMarkReadTargetActiveVersusNonActiveActivity() async throws {
    let clock = NotificationsManualClock()
    let ingestor = NotificationsFakeIngestor()
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

    let model = try activeModel(in: hub)
    ingestor.emit(makeItem("older", offset: 1))
    ingestor.emit(makeItem("newest", offset: 2))
    await settle()
    #expect(model.activeActivityID == "newest")
    #expect(hub.activities.ranked.first?.activity.title == "Mail (2)")

    // Dismissing non-active item preserves active Live Activity and updates unread badge.
    model.dismiss(id: "older")
    await settle()
    #expect(model.activeActivityID == "newest")
    #expect(hub.activities.ranked.first?.activity.title == "Mail")

    // Re-add an older unread item and verify badge refreshes without resetting expiry.
    await clock.advance(by: 4)
    ingestor.emit(makeItem("older-2", offset: 1.5))
    await settle()
    #expect(model.activeActivityID == "newest")
    #expect(hub.activities.ranked.first?.activity.title == "Mail (2)")
    #expect(clock.sleeperCount == 1)

    // Marking the non-active item read preserves active activity and drops badge back to 1.
    model.markRead(id: "older-2")
    await settle()
    #expect(model.activeActivityID == "newest")
    #expect(hub.activities.ranked.first?.activity.title == "Mail")

    // Marking active item read ends Live Activity immediately.
    model.markRead(id: "newest")
    await settle()
    #expect(model.activeActivityID == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func stopIsIdempotent() async throws {
    let ingestor = NotificationsFakeIngestor()
    let clock = NotificationsManualClock()
    let hub = NotchRig(store: InMemoryStore())
    try hub.plugins.register(NotificationsPlugin.self) {
      NotificationsPlugin(
        ingestorFactory: { ingestor },
        clock: clock.notificationClock
      )
    }
    hub.plugins.setEnabled(true, for: id)

    let model = try activeModel(in: hub)
    ingestor.emit(makeItem("n1", offset: 1))
    await settle()

    model.stop()
    model.stop()
    await settle()
    #expect(model.isStopped)
    #expect(ingestor.stopCount == 1)
    #expect(clock.sleeperCount == 0)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
  }
}
