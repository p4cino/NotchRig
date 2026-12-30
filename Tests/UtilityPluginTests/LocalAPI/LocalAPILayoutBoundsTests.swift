#if os(macOS)
  import AppKit
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import SwiftUI
  import Testing

  @testable import PluginLocalAPI

  @Suite("LocalAPILayoutBounds")
  @MainActor
  struct LocalAPILayoutBoundsTests {
    private static let bounds = CGSize(width: 608, height: 192)
    private static let tolerance: CGFloat = 0.5

    @Test func emptyStateFitsExpandedNotch() throws {
      let hub = NotchRig(store: InMemoryStore())
      try hub.plugins.register(LocalAPIPlugin.self) {
        LocalAPIPlugin(
          socketPathProvider: { "/Users/example/Library/Application Support/NotchRig/api.sock" },
          serverFactory: { _ in LayoutFakeServer() }
        )
      }
      hub.plugins.setEnabled(true, for: LocalAPIPlugin.manifest.id)
      let plugin = try #require(
        hub.plugins.activePlugin(LocalAPIPlugin.manifest.id) as? LocalAPIPlugin
      )
      let coordinator = try #require(plugin.coordinator)
      assertFitsBounds(LocalAPIView(coordinator: coordinator))
    }

    @Test func errorStateFitsExpandedNotch() throws {
      let hub = NotchRig(store: InMemoryStore())
      try hub.plugins.register(LocalAPIPlugin.self) {
        LocalAPIPlugin(
          socketPathProvider: { "/tmp/very/long/example/path/to/socket.sock" },
          serverFactory: { _ in
            LayoutFakeServer(
              error: LocalAPISocketError.pathTooLong(
                length: 120,
                maxLength: 103,
                path: "/tmp/very/long/example/path/to/socket.sock"
              )
            )
          }
        )
      }
      hub.plugins.setEnabled(true, for: LocalAPIPlugin.manifest.id)
      let plugin = try #require(
        hub.plugins.activePlugin(LocalAPIPlugin.manifest.id) as? LocalAPIPlugin
      )
      let coordinator = try #require(plugin.coordinator)
      assertFitsBounds(LocalAPIView(coordinator: coordinator))
    }

    @Test func populatedActivitiesFitExpandedNotch() throws {
      let hub = NotchRig(store: InMemoryStore())
      try hub.plugins.register(LocalAPIPlugin.self) {
        LocalAPIPlugin(
          socketPathProvider: { "/tmp/nh-layout.sock" },
          serverFactory: { _ in LayoutFakeServer() }
        )
      }
      hub.plugins.setEnabled(true, for: LocalAPIPlugin.manifest.id)
      let plugin = try #require(
        hub.plugins.activePlugin(LocalAPIPlugin.manifest.id) as? LocalAPIPlugin
      )
      let coordinator = try #require(plugin.coordinator)

      for index in 1...5 {
        _ = coordinator.handle(
          .publish(
            LocalPublishRequest(
              key: "activity-with-long-identifier-\(index)",
              title: "Long-running script task #\(index) that must truncate cleanly in the notch",
              systemImage: "hammer.fill",
              kind: index.isMultiple(of: 2) ? .progress : .text,
              text: index.isMultiple(of: 2)
                ? nil : "Detailed status text verifying horizontal containment inside 608x192 pt",
              value: index.isMultiple(of: 2) ? 0.65 : nil,
              priority: index == 1 ? .timeSensitive : .standard,
              ttlSeconds: 120
            )
          )
        )
      }

      assertFitsBounds(LocalAPIView(coordinator: coordinator))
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

  @MainActor
  private final class LayoutFakeServer: LocalAPIServerControlling {
    let error: (any Error)?

    init(error: (any Error)? = nil) {
      self.error = error
    }

    func start(
      handler: @escaping @MainActor @Sendable (LocalAPIRequest) -> LocalAPIResponse
    ) throws {
      _ = handler
      if let error {
        throw error
      }
    }

    func stop() {}
  }
#endif
