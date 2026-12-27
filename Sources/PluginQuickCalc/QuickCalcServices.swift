import Foundation

/// Writes plain text to the clipboard. Replaced in tests.
@MainActor
protocol QuickCalcPasteboardWriter: AnyObject {
  func copy(_ text: String)
}

/// Presents the floating quick-input panel with live evaluation preview. Replaced in tests.
@MainActor
protocol QuickCalcPresenter: AnyObject {
  func present(
    hideFromScreenCapture: Bool,
    evaluate: @escaping @MainActor (String) -> Result<QuickCalcResult, QuickCalcEngine.EngineError>,
    commit: @escaping @MainActor (QuickCalcResult) -> Void
  )
  func dismiss()
}

/// Injectable dependencies for `QuickCalcModel`.
struct QuickCalcServices {
  let httpClient: any CurrencyRateHTTPClient
  let pasteboard: any QuickCalcPasteboardWriter
  let presenter: any QuickCalcPresenter
  let now: @MainActor () -> Date
}
