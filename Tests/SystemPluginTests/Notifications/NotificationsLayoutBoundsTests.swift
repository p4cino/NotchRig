#if os(macOS)
  import AppKit
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import SwiftUI
  import Testing

  @testable import PluginNotifications

  @Suite("NotificationsLayoutBounds")
  @MainActor
  struct NotificationsLayoutBoundsTests {
    private static let bounds = CGSize(width: 608, height: 192)
    private static let tolerance: CGFloat = 0.5

    @Test func emptyStateFitsExpandedNotch() throws {
      let hub = NotchRig(store: InMemoryStore())
      try hub.plugins.register(NotificationsPlugin.self) {
        NotificationsPlugin(
          ingestorFactory: { NotificationsFakeIngestor() },
          clock: NotificationsManualClock().notificationClock
        )
      }
      hub.plugins.setEnabled(true, for: NotificationsPlugin.manifest.id)
      let plugin = try #require(
        hub.plugins.activePlugin(NotificationsPlugin.manifest.id) as? NotificationsPlugin
      )
      let model = try #require(plugin.model)
      #expect(model.items.isEmpty)

      assertFitsBounds(NotificationsView(model: model))
    }

    @Test func fivePopulatedNotificationsFitExpandedNotch() throws {
      let ingestor = NotificationsFakeIngestor()
      let clock = NotificationsManualClock()
      let hub = NotchRig(store: InMemoryStore())
      try hub.plugins.register(NotificationsPlugin.self) {
        NotificationsPlugin(
          ingestorFactory: { ingestor },
          clock: clock.notificationClock
        )
      }
      hub.plugins.setEnabled(true, for: NotificationsPlugin.manifest.id)
      let plugin = try #require(
        hub.plugins.activePlugin(NotificationsPlugin.manifest.id) as? NotificationsPlugin
      )
      let model = try #require(plugin.model)

      for index in 1...5 {
        ingestor.emit(
          NotificationItem(
            id: "layout-\(index)",
            bundleID: "com.example.very.long.bundle.identifier.number.\(index)",
            appName: "Communication App \(index)",
            title:
              "Urgent thread update #\(index) with a deliberately long subject line that must truncate cleanly",
            body:
              "Detailed preview message \(index) containing enough words to verify horizontal containment and vertical scrolling inside the 608x192 pt notch viewport.",
            receivedAt: clock.now.addingTimeInterval(Double(index * 60)),
            isRead: index <= 2
          )
        )
      }
      #expect(model.items.count == 5)

      assertFitsBounds(NotificationsView(model: model))
    }

    private func assertFitsBounds<Content: View>(
      _ view: Content,
      sourceLocation: SourceLocation = #_sourceLocation
    ) {
      let controller = NSHostingController(rootView: view)
      let size = controller.sizeThatFits(in: Self.bounds)
      #expect(
        size.width <= Self.bounds.width + Self.tolerance,
        "View width \(size.width) exceeded notch bound \(Self.bounds.width)",
        sourceLocation: sourceLocation
      )
      #expect(
        size.height <= Self.bounds.height + Self.tolerance,
        "View height \(size.height) exceeded notch bound \(Self.bounds.height)",
        sourceLocation: sourceLocation
      )
      #expect(size.width > 0 && size.height > 0, sourceLocation: sourceLocation)
    }
  }
#endif
