import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginTranslate

actor TranslateFakeEngineState {
  var statusValue: LanguagePackStatus = .installed
  var translatedText = "Cześć"
  var errorToThrow: (any Error)?
  var holdsTranslate = false
  private(set) var translateCalls: [(String, TranslationLanguage, TranslationLanguage)] = []
  private var continuation: CheckedContinuation<String, any Error>?

  func setStatus(_ status: LanguagePackStatus) { statusValue = status }
  func setTranslatedText(_ text: String) { translatedText = text }
  func setError(_ error: (any Error)?) { errorToThrow = error }
  func setHoldsTranslate(_ holds: Bool) { holdsTranslate = holds }

  func status(from source: TranslationLanguage, to target: TranslationLanguage)
    -> LanguagePackStatus
  {
    statusValue
  }

  func translate(
    text: String,
    from source: TranslationLanguage,
    to target: TranslationLanguage
  ) async throws -> String {
    translateCalls.append((text, source, target))
    if holdsTranslate {
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation = $0 }
      } onCancel: {
        Task { await self.cancelHeld() }
      }
    }
    if let errorToThrow { throw errorToThrow }
    return translatedText
  }

  func finishHeld(with text: String) {
    continuation?.resume(returning: text)
    continuation = nil
  }

  private func cancelHeld() {
    continuation?.resume(throwing: CancellationError())
    continuation = nil
  }
}

struct TranslateFakeEngine: TranslationEngine {
  let state: TranslateFakeEngineState

  func status(from source: TranslationLanguage, to target: TranslationLanguage) async
    -> LanguagePackStatus
  {
    await state.status(from: source, to: target)
  }

  func translate(
    text: String,
    from source: TranslationLanguage,
    to target: TranslationLanguage
  ) async throws -> String {
    try await state.translate(text: text, from: source, to: target)
  }
}

final class TranslateFakeDictionary: DictionaryLookup, Sendable {
  let definition: String?
  let callLog: TranslateDictionaryCallLog

  init(
    definition: String? = nil, callLog: TranslateDictionaryCallLog = TranslateDictionaryCallLog()
  ) {
    self.definition = definition
    self.callLog = callLog
  }

  func define(_ term: String) -> String? {
    callLog.record(term)
    return definition
  }
}

final class TranslateDictionaryCallLog: Sendable {
  private let terms = Mutex<[String]>([])
  func record(_ term: String) { terms.withLock { $0.append(term) } }
  var recorded: [String] { terms.withLock { $0 } }
}

@MainActor
final class TranslateFakeClipboard: TranslateClipboardReader {
  var value: String?
  private(set) var readCount = 0

  func readString() -> String? {
    readCount += 1
    return value
  }
}

@MainActor
final class TranslateFakePasteboard: TranslatePasteboardWriter {
  private(set) var copied: [String] = []
  func copy(_ text: String) { copied.append(text) }
}

@MainActor
final class TranslateFakeInputPanel: TranslateInputPanelPresenter {
  private(set) var presentCount = 0
  private(set) var dismissCount = 0
  private(set) var lastSubmit: (@MainActor (String) -> Void)?

  func present(
    initialText: String,
    source: TranslationLanguage,
    target: TranslationLanguage,
    onSubmit: @escaping @MainActor (String) -> Void
  ) {
    presentCount += 1
    lastSubmit = onSubmit
  }

  func dismiss() {
    dismissCount += 1
    lastSubmit = nil
  }
}

@MainActor
final class TranslateFixture {
  let store = InMemoryStore()
  let engineState = TranslateFakeEngineState()
  let dictionaryLog = TranslateDictionaryCallLog()
  let dictionary: TranslateFakeDictionary
  let clipboard = TranslateFakeClipboard()
  let pasteboard = TranslateFakePasteboard()
  let panel = TranslateFakeInputPanel()
  let hub: NotchHub
  var now = Date(timeIntervalSince1970: 1_700_000_000)
  private var nextID = 1

  var id: PluginID { TranslatePlugin.manifest.id }

  init(dictionaryDefinition: String? = "noun: a greeting") throws {
    hub = NotchHub(store: store)
    dictionary = TranslateFakeDictionary(definition: dictionaryDefinition, callLog: dictionaryLog)
    let engine = TranslateFakeEngine(state: engineState)
    try hub.plugins.register(TranslatePlugin.self) { [self] in
      TranslatePlugin(services: { [self] in
        TranslateServices(
          engine: engine,
          dictionary: dictionary,
          clipboard: clipboard,
          pasteboard: pasteboard,
          inputPanel: panel,
          now: { [self] in now },
          makeID: { [self] in makeID() }
        )
      })
    }
  }

  func makeID() -> UUID {
    defer { nextID += 1 }
    return UUID(uuidString: String(format: "00000000-0000-0000-0002-%012d", nextID))!
  }

  func model() throws -> TranslateModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? TranslatePlugin)
    return try #require(plugin.model)
  }

  func awaitIdle() async {
    for _ in 0..<25 {
      await Task.yield()
    }
  }
}
