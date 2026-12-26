#if os(macOS)
  import AppKit
  import Foundation

  @MainActor
  final class MacQuickCalcPasteboardWriter: QuickCalcPasteboardWriter {
    func copy(_ text: String) {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
    }
  }

  extension QuickCalcServices {
    @MainActor
    static func system() -> QuickCalcServices {
      QuickCalcServices(
        httpClient: URLSessionCurrencyRateClient(),
        pasteboard: MacQuickCalcPasteboardWriter(),
        presenter: QuickCalcInputPanelPresenter(),
        now: { Date() }
      )
    }
  }
#endif
