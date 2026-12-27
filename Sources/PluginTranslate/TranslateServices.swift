import Foundation

/// Offline translation backend (wraps Apple `Translation` framework on macOS).
public protocol TranslationEngine: Sendable {
  func status(from source: TranslationLanguage, to target: TranslationLanguage) async
    -> LanguagePackStatus
  func translate(
    text: String,
    from source: TranslationLanguage,
    to target: TranslationLanguage
  ) async throws -> String
}

/// Offline system dictionary lookup (wraps `DCSCopyTextDefinition` on macOS).
public protocol DictionaryLookup: Sendable {
  func define(_ term: String) -> String?
}

/// Explicit, on-demand clipboard reader. Called only when the user clicks *Translate Clipboard*.
@MainActor
public protocol TranslateClipboardReader: AnyObject {
  func readString() -> String?
}

/// Writes translated text to the clipboard on explicit user click.
@MainActor
public protocol TranslatePasteboardWriter: AnyObject {
  func copy(_ text: String)
}

/// Floating pop-out input panel for typing text to translate without making the notch key.
@MainActor
public protocol TranslateInputPanelPresenter: AnyObject {
  func present(
    initialText: String,
    source: TranslationLanguage,
    target: TranslationLanguage,
    onSubmit: @escaping @MainActor (String) -> Void
  )
  func dismiss()
}

/// Dependency bundle for `TranslateModel`.
@MainActor
public struct TranslateServices {
  public let engine: any TranslationEngine
  public let dictionary: any DictionaryLookup
  public let clipboard: any TranslateClipboardReader
  public let pasteboard: any TranslatePasteboardWriter
  public let inputPanel: any TranslateInputPanelPresenter
  public let availableLanguages: [TranslationLanguage]
  public let now: () -> Date
  public let makeID: () -> UUID

  public init(
    engine: any TranslationEngine,
    dictionary: any DictionaryLookup,
    clipboard: any TranslateClipboardReader,
    pasteboard: any TranslatePasteboardWriter,
    inputPanel: any TranslateInputPanelPresenter,
    availableLanguages: [TranslationLanguage] = TranslationLanguage.defaults,
    now: @escaping () -> Date = { Date() },
    makeID: @escaping () -> UUID = { UUID() }
  ) {
    self.engine = engine
    self.dictionary = dictionary
    self.clipboard = clipboard
    self.pasteboard = pasteboard
    self.inputPanel = inputPanel
    self.availableLanguages = availableLanguages
    self.now = now
    self.makeID = makeID
  }
}
