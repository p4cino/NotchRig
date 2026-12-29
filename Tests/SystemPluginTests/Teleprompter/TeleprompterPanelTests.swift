#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import NotchTestSupport
  import Testing

  @testable import PluginTeleprompter

  /// What the window under the camera promises. The panels are built here but never put on the
  /// screen, so nothing appears on the machine that runs the tests.
  @MainActor
  struct TeleprompterPanelTests {
    @Test func thePanelIsHiddenFromScreenCaptureWhateverTheHostSays() {
      #expect(TeleprompterPanelController.sharingType == .none)
      #expect(TeleprompterPanel().sharingType == .none)
    }

    @Test func thePanelNeverTakesFocus() {
      let panel = TeleprompterPanel()
      #expect(!panel.canBecomeKey)
      #expect(!panel.canBecomeMain)
      #expect(!panel.isVisible)
    }

    @Test(.enabled(if: !NSScreen.screens.isEmpty))
    func aShownPanelIsHiddenFromCaptureAndHidingItReleasesTheModel() async throws {
      _ = NSApplication.shared
      let controller = TeleprompterPanelController(ordersFront: false)
      weak var weakModel: TeleprompterModel?
      do {
        let model = TeleprompterModel(
          context: PluginContext(
            manifest: TeleprompterPlugin.manifest, host: TeleprompterRecordingHost(),
            store: InMemoryStore()),
          clock: TeleprompterTestClock().clock, store: TeleprompterMemoryStore(),
          panel: TeleprompterNoPanel())
        weakModel = model
        try #require(controller.show(model: model))
        let panel = try #require(controller.panel)
        #expect(panel.sharingType == .none)
        #expect(panel.frame.width > 0 && panel.frame.height > 0)
      }

      // The panel's view holds the model until the panel is taken down.
      #expect(weakModel != nil)
      controller.hide()
      #expect(controller.panel == nil)
      await settle()
      #expect(weakModel == nil)
    }

    @Test(.enabled(if: !NSScreen.screens.isEmpty))
    func hidingWithoutAPanelIsHarmlessAndAPanelCanBeShownAgain() throws {
      _ = NSApplication.shared
      let controller = TeleprompterPanelController(ordersFront: false)
      controller.hide()
      let model = TeleprompterModel(
        context: PluginContext(
          manifest: TeleprompterPlugin.manifest, host: TeleprompterRecordingHost(),
          store: InMemoryStore()),
        clock: TeleprompterTestClock().clock, store: TeleprompterMemoryStore(),
        panel: TeleprompterNoPanel())
      try #require(controller.show(model: model))
      let first = try #require(controller.panel)
      controller.hide()
      try #require(controller.show(model: model))
      let second = try #require(controller.panel)
      #expect(second !== first)
      controller.hide()
    }
  }
#endif
