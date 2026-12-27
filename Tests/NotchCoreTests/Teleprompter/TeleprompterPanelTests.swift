#if os(macOS)
  import AppKit
  import Testing

  @testable import PluginTeleprompter

  /// What the window under the camera promises about screen capture. The panel is built here, not
  /// shown, so nothing appears on the screen of the machine that runs the tests.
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
  }
#endif
