import Foundation

/// Persisted preferences for `PluginNotifications`.
public struct NotificationsSettings: Hashable, Codable, Sendable {
  public static let preferenceKey = "settings"
  public static let liveActivityDurationRange: ClosedRange<TimeInterval> = 2...30
  public static let defaultLiveActivityDurationSeconds: TimeInterval = 8

  public var filterPolicy: NotificationFilterPolicy
  public var maxQueueSize: Int
  public var liveActivityEnabled: Bool
  public var liveActivityDurationSeconds: TimeInterval

  public init(
    filterPolicy: NotificationFilterPolicy = NotificationFilterPolicy(),
    maxQueueSize: Int = NotificationQueue.defaultCapacity,
    liveActivityEnabled: Bool = true,
    liveActivityDurationSeconds: TimeInterval = defaultLiveActivityDurationSeconds
  ) {
    self.filterPolicy = filterPolicy
    self.maxQueueSize = Self.clampQueueSize(maxQueueSize)
    self.liveActivityEnabled = liveActivityEnabled
    self.liveActivityDurationSeconds = Self.clampActivityDuration(liveActivityDurationSeconds)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let filterPolicy =
      try container.decodeIfPresent(NotificationFilterPolicy.self, forKey: .filterPolicy)
      ?? NotificationFilterPolicy()
    let maxQueueSize =
      try container.decodeIfPresent(Int.self, forKey: .maxQueueSize)
      ?? NotificationQueue.defaultCapacity
    let liveActivityEnabled =
      try container.decodeIfPresent(Bool.self, forKey: .liveActivityEnabled) ?? true
    let duration =
      try container.decodeIfPresent(TimeInterval.self, forKey: .liveActivityDurationSeconds)
      ?? Self.defaultLiveActivityDurationSeconds
    self.init(
      filterPolicy: filterPolicy,
      maxQueueSize: maxQueueSize,
      liveActivityEnabled: liveActivityEnabled,
      liveActivityDurationSeconds: duration
    )
  }

  public nonisolated static func clampQueueSize(_ value: Int) -> Int {
    min(
      max(value, NotificationQueue.capacityRange.lowerBound),
      NotificationQueue.capacityRange.upperBound)
  }

  public nonisolated static func clampActivityDuration(_ value: TimeInterval) -> TimeInterval {
    guard value.isFinite else { return defaultLiveActivityDurationSeconds }
    return min(
      max(value, liveActivityDurationRange.lowerBound),
      liveActivityDurationRange.upperBound
    )
  }
}
