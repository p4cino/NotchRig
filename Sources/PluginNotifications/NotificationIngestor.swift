/// Source of notifications fed into `PluginNotifications`.
///
/// Built-in default is `NoOpNotificationIngestor` because macOS provides no public API to read
/// third-party app notifications. Future safe sources (such as a local CLI/socket API or Slack
/// Web API integration) conform here without coupling the core queue to private APIs.
@MainActor
public protocol NotificationIngestor: AnyObject {
  func start(onNotification: @escaping @MainActor @Sendable (NotificationItem) -> Void)
  func stop()
}

/// Default safe ingestor that emits nothing, starts no observers, and requests no permissions.
@MainActor
public final class NoOpNotificationIngestor: NotificationIngestor {
  public init() {}

  public func start(onNotification: @escaping @MainActor @Sendable (NotificationItem) -> Void) {}

  public func stop() {}
}
