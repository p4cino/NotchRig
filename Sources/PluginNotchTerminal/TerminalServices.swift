import Foundation

/// Writes plain text to the system clipboard. Replaced in tests.
@MainActor
protocol TerminalPasteboardWriter: AnyObject {
  func copy(_ text: String)
}

/// Presents the non-activating pop-out command input panel. Replaced in tests.
@MainActor
protocol TerminalCommandPresenter: AnyObject {
  func present(
    shellModeEnabled: Bool,
    hideFromScreenCapture: Bool,
    workingDirectory: String,
    submit: @escaping @MainActor (String) -> String?
  )
  func dismiss()
}

/// All injectable dependencies for `NotchTerminalModel`.
struct TerminalServices {
  let runner: any TerminalProcessRunner
  let historyStore: any TerminalHistoryStore
  let pasteboard: any TerminalPasteboardWriter
  let presenter: any TerminalCommandPresenter
  let directoryValidator: any TerminalDirectoryValidator
  let hostEnvironment: @MainActor () -> [String: String]
  let now: @MainActor () -> Date
  let makeID: @MainActor () -> UUID
  let sleep: @MainActor (TimeInterval) async throws -> Void
}
