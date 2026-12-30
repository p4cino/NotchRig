import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Filtered, bounded notification queue with zero unsolicited permissions or private APIs.
public final class NotificationsPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.notifications"),
    name: L10n.string("Notifications"),
    summary: L10n.string("Filtered notification queue without private APIs."),
    category: .communication,
    systemImage: "bell.badge",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .calls
  )

  private(set) var model: NotificationsModel?
  private let ingestorFactory: @MainActor () -> any NotificationIngestor
  private let clock: NotificationClock
  private let isFocusSuppressed: @MainActor () -> Bool

  public convenience init() {
    self.init(
      ingestorFactory: { NoOpNotificationIngestor() },
      clock: .system,
      isFocusSuppressed: { false }
    )
  }

  public convenience init(isFocusSuppressed: @escaping @MainActor () -> Bool) {
    self.init(
      ingestorFactory: { NoOpNotificationIngestor() },
      clock: .system,
      isFocusSuppressed: isFocusSuppressed
    )
  }

  init(
    ingestorFactory: @escaping @MainActor () -> any NotificationIngestor,
    clock: NotificationClock,
    isFocusSuppressed: @escaping @MainActor () -> Bool = { false }
  ) {
    self.ingestorFactory = ingestorFactory
    self.clock = clock
    self.isFocusSuppressed = isFocusSuppressed
  }

  public func start(context: PluginContext) {
    let ingestor = ingestorFactory()
    model = NotificationsModel(
      context: context,
      ingestor: ingestor,
      clock: clock,
      isFocusSuppressed: isFocusSuppressed
    )
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(NotificationsView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(NotificationsSettingsView(model: $0)) }
    }
  #endif
}
