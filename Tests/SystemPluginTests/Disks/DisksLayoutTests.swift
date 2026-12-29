#if os(macOS)
  import AppKit
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import SwiftUI
  import Testing

  @testable import PluginDisks

  /// The tab must fit the 608 × 192 pt content area of the expanded notch, with a long failure.
  /// The list scrolls, so this proves the pinned parts (notice, card) fit, not every row at once.
  @MainActor
  struct DisksLayoutTests {
    @Test func tabFitsTheExpandedNotch() async throws {
      let source = DisksFakeSource()
      let ejector = DisksFakeEjector()
      ejector.failure = DisksBusyError()
      source.volumes = [.backup, .stick, .sdCard]
      let hub = NotchHub(store: InMemoryStore())
      let clock = TestClock()
      try hub.plugins.register(DisksPlugin.self) {
        DisksPlugin(
          source: source, ejector: ejector,
          clock: DiskClock(
            now: { clock.now }, sleep: { try await clock.sleep($0) }))
      }
      hub.plugins.setEnabled(true, for: DisksPlugin.manifest.id)
      await settle()
      let model = try #require(
        (hub.plugins.activePlugin(DisksPlugin.manifest.id) as? DisksPlugin)?.model)
      model.eject(.stick)
      await settle()

      for state in 0..<2 {
        if state == 1 { model.clearNotice() }
        let controller = NSHostingController(rootView: DisksView(model: model))
        let size = controller.sizeThatFits(in: CGSize(width: 608, height: 192))
        #expect(size.width <= 608.5)
        #expect(size.height <= 192.5)
        #expect(size.width > 0 && size.height > 0)
      }
    }
  }
#endif
