#if os(macOS)
  import AppKit
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import SwiftUI
  import Testing

  @testable import PluginSlack

  @Suite("SlackLayoutBounds")
  @MainActor
  struct SlackLayoutBoundsTests {
    private static let bounds = CGSize(width: 608, height: 192)
    private static let tolerance: CGFloat = 0.5

    @Test func noTokenFitsTheExpandedNotch() throws {
      let fixture = try SlackFixture(hasToken: false)
      assertFitsBounds(SlackView(model: try #require(fixture.model)))
    }

    @Test func aLongListFitsTheExpandedNotch() async throws {
      let long = String(repeating: "A very long message that must be clipped. ", count: 20)
      let mentions = (1...12).map {
        slackMention(
          $0, at: 978_307_000 + Double($0), author: "U\($0)",
          handle: "someone-with-a-rather-long-handle-\($0)", text: long)
      }
      let fixture = try SlackFixture(service: SlackFakeService(mentions: mentions))
      let model = try #require(fixture.model)
      model.tabDidAppear()
      try await waitUntil { fixture.fake?.mentionCalls == 1 && model.status != .loading }
      await settle()
      #expect(model.mentions.count == 12)
      assertFitsBounds(SlackView(model: model))
    }

    @Test func settingsViewBuilds() throws {
      let fixture = try SlackFixture()
      let model = try #require(fixture.model)
      let controller = NSHostingController(rootView: Form { SlackSettingsView(model: model) })
      #expect(controller.sizeThatFits(in: CGSize(width: 520, height: 2_000)).height > 0)
    }

    private func assertFitsBounds<Content: View>(
      _ view: Content, sourceLocation: SourceLocation = #_sourceLocation
    ) {
      let controller = NSHostingController(rootView: view)
      let size = controller.sizeThatFits(in: Self.bounds)
      #expect(
        size.width <= Self.bounds.width + Self.tolerance,
        "View width \(size.width) exceeded notch bound \(Self.bounds.width)",
        sourceLocation: sourceLocation)
      #expect(
        size.height <= Self.bounds.height + Self.tolerance,
        "View height \(size.height) exceeded notch bound \(Self.bounds.height)",
        sourceLocation: sourceLocation)
      #expect(size.width > 0 && size.height > 0, sourceLocation: sourceLocation)
    }
  }
#endif
