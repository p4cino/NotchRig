import Foundation
import NotchPluginSDK
import Observation

/// Coordinates filtering, bounded queueing, commands, and optional transient Live Activities.
@Observable
@MainActor
final class NotificationsModel {
  static let activityKey = "notifications.latest"
  static let dismissAllCommandKey = "notifications.dismissAll"
  static let markAllReadCommandKey = "notifications.markAllRead"

  var settings: NotificationsSettings {
    didSet {
      let normalized = NotificationsSettings(
        filterPolicy: settings.filterPolicy,
        maxQueueSize: settings.maxQueueSize,
        liveActivityEnabled: settings.liveActivityEnabled,
        liveActivityDurationSeconds: settings.liveActivityDurationSeconds
      )
      if settings != normalized {
        settings = normalized
        return
      }
      guard settings != lastAppliedSettings else { return }
      lastAppliedSettings = settings
      applySettingsChange(to: settings)
    }
  }

  private(set) var queue: NotificationQueue
  private(set) var activeActivityID: String?
  private(set) var isStopped = false

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let ingestor: any NotificationIngestor
  @ObservationIgnored private let clock: NotificationClock
  @ObservationIgnored private let isFocusSuppressed: @MainActor () -> Bool
  @ObservationIgnored private var lastAppliedSettings: NotificationsSettings
  @ObservationIgnored private var expiryTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0

  init(
    context: PluginContext,
    ingestor: any NotificationIngestor,
    clock: NotificationClock,
    isFocusSuppressed: @escaping @MainActor () -> Bool = { false }
  ) {
    self.context = context
    self.ingestor = ingestor
    self.clock = clock
    self.isFocusSuppressed = isFocusSuppressed

    let loaded: NotificationsSettings =
      context.preference(forKey: NotificationsSettings.preferenceKey) ?? NotificationsSettings()
    self.settings = loaded
    self.lastAppliedSettings = loaded
    self.queue = NotificationQueue(capacity: loaded.maxQueueSize)

    refreshCommands()
    let expectedGeneration = generation
    ingestor.start { [weak self] item in
      guard let self, !self.isStopped, self.generation == expectedGeneration else { return }
      _ = self.ingest(item)
    }
  }

  var items: [NotificationItem] { queue.items }
  var unreadCount: Int { queue.unreadCount }

  /// Accepts an incoming notification if active and allowed by the per-app filter policy.
  @discardableResult
  func ingest(_ item: NotificationItem) -> Bool {
    guard !isStopped else { return false }
    guard settings.filterPolicy.allows(item) else { return false }
    guard queue.enqueue(item) else { return false }

    refreshCommands()
    if !item.isRead {
      if queue.newestUnread?.id == item.id {
        publishLiveActivityIfAllowed(for: item)
      } else {
        refreshActiveLiveActivityBadge()
      }
    }
    return true
  }

  func dismiss(id: String) {
    guard !isStopped else { return }
    guard queue.dismiss(id: id) else { return }
    if activeActivityID == id {
      endLiveActivity()
    } else {
      refreshActiveLiveActivityBadge()
    }
    refreshCommands()
  }

  func dismissAll() {
    guard !isStopped else { return }
    queue.dismissAll()
    endLiveActivity()
    refreshCommands()
  }

  func markRead(id: String) {
    guard !isStopped else { return }
    guard queue.markRead(id: id) else { return }
    if activeActivityID == id {
      endLiveActivity()
    } else {
      refreshActiveLiveActivityBadge()
    }
    refreshCommands()
  }

  func markAllRead() {
    guard !isStopped else { return }
    guard queue.markAllRead() > 0 else { return }
    endLiveActivity()
    refreshCommands()
  }

  func setFilterMode(_ mode: NotificationFilterMode) {
    guard !isStopped else { return }
    settings.filterPolicy.mode = mode
  }

  @discardableResult
  func addBundleID(_ raw: String, to list: NotificationFilterMode) -> Bool {
    guard !isStopped else { return false }
    return settings.filterPolicy.addBundleID(raw, to: list)
  }

  func removeBundleID(_ raw: String, from list: NotificationFilterMode) {
    guard !isStopped else { return }
    settings.filterPolicy.removeBundleID(raw, from: list)
  }

  /// Synchronously releases the ingestor, expiry task, Live Activity, and commands.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation &+= 1
    ingestor.stop()
    expiryTask?.cancel()
    expiryTask = nil
    activeActivityID = nil
    context.endActivity(key: Self.activityKey)
    context.setCommands([])
  }

  // MARK: - Live Activity

  private func publishLiveActivityIfAllowed(for item: NotificationItem) {
    guard !isStopped, settings.liveActivityEnabled, !isFocusSuppressed() else {
      endLiveActivity()
      return
    }

    expiryTask?.cancel()
    expiryTask = nil
    activeActivityID = item.id
    publishActivitySnapshot(for: item)

    let duration = settings.liveActivityDurationSeconds
    let expectedGeneration = generation
    let expectedID = item.id
    expiryTask = context.run { [weak self, clock] in
      do {
        try await clock.sleep(duration)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      guard let self, !self.isStopped, self.generation == expectedGeneration else { return }
      guard self.activeActivityID == expectedID else { return }
      self.endLiveActivity()
    }
  }

  private func refreshActiveLiveActivityBadge() {
    guard let activeActivityID else { return }
    guard !isStopped, settings.liveActivityEnabled, !isFocusSuppressed() else {
      endLiveActivity()
      return
    }
    guard let activeItem = queue.items.first(where: { $0.id == activeActivityID }) else {
      endLiveActivity()
      return
    }
    publishActivitySnapshot(for: activeItem)
  }

  private func publishActivitySnapshot(for item: NotificationItem) {
    let unread = queue.unreadCount
    let title = unread > 1 ? "\(item.appName) (\(unread))" : item.appName
    let activity = LiveActivity(
      key: Self.activityKey,
      title: title,
      systemImage: "bell.badge",
      content: .text(item.title),
      priority: .standard,
      relevantContexts: [],
      action: LiveActivity.Action(
        title: L10n.string("Clear"), commandKey: Self.dismissAllCommandKey)
    )
    context.publish(activity)
  }

  private func endLiveActivity() {
    expiryTask?.cancel()
    expiryTask = nil
    activeActivityID = nil
    context.endActivity(key: Self.activityKey)
  }

  // MARK: - Persistence & Commands

  private func applySettingsChange(to newValue: NotificationsSettings) {
    guard !isStopped else { return }
    let evicted = queue.setCapacity(newValue.maxQueueSize)
    if let activeActivityID, evicted.contains(activeActivityID) {
      endLiveActivity()
    }
    if !newValue.liveActivityEnabled {
      endLiveActivity()
    }
    refreshCommands()
    saveSettings()
  }

  private func saveSettings() {
    do {
      try context.setPreference(settings, forKey: NotificationsSettings.preferenceKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive stop() by one update; ignore obsolete writes.
    } catch {
      assertionFailure("NotificationsSettings must always be encodable: \(error)")
    }
  }

  private func refreshCommands() {
    guard !isStopped else { return }
    var commands: [PluginCommand] = []
    if queue.unreadCount > 0 {
      commands.append(
        PluginCommand(
          key: Self.markAllReadCommandKey,
          title: L10n.string("Mark All Notifications Read"),
          keywords: ["notifications", "read", "clear unread"],
          systemImage: "envelope.open"
        ) { [weak self] in
          self?.markAllRead()
        }
      )
    }
    if !queue.isEmpty {
      commands.append(
        PluginCommand(
          key: Self.dismissAllCommandKey,
          title: L10n.string("Dismiss All Notifications"),
          keywords: ["notifications", "clear", "dismiss"],
          systemImage: "bell.slash"
        ) { [weak self] in
          self?.dismissAll()
        }
      )
    }
    context.setCommands(commands)
  }
}
