import Foundation
import NotchPluginSDK
import Observation

/// State and orchestration for 100% offline translation and dictionary lookup.
///
/// Only the selected language pair (`sourceLanguageCode` / `targetLanguageCode`) is persisted.
/// Input text, results, and bounded history stay strictly in memory and are cleared on `stop()`.
/// There is zero background clipboard polling and zero network access.
@MainActor
@Observable
public final class TranslateModel {
  public static let maxHistoryCount = 20
  public static let maxInputLength = 5_000
  public static let maxDictionaryTermLength = 48
  public static let maxDictionaryWordCount = 3

  static let sourceLanguageKey = "sourceLanguageCode"
  static let targetLanguageKey = "targetLanguageCode"

  public let availableLanguages: [TranslationLanguage]

  public var sourceLanguage: TranslationLanguage {
    didSet {
      guard !isStopped, oldValue != sourceLanguage else { return }
      persistLanguagePair()
      cancelInFlight()
      lastError = nil
      refreshPackStatus()
    }
  }

  public var targetLanguage: TranslationLanguage {
    didSet {
      guard !isStopped, oldValue != targetLanguage else { return }
      persistLanguagePair()
      cancelInFlight()
      lastError = nil
      refreshPackStatus()
    }
  }

  public var inputText = ""
  public private(set) var isTranslating = false
  public private(set) var lastResult: TranslationResult?
  public private(set) var lastError: TranslationFailure?
  public private(set) var packStatus: LanguagePackStatus?
  public private(set) var history: [TranslationHistoryEntry] = []
  public private(set) var lastCopiedText: String?

  private let context: PluginContext
  private let services: TranslateServices
  private var isStopped = false
  private var generation: UInt64 = 0
  private var statusGeneration: UInt64 = 0
  private var inFlightTask: Task<Void, Never>?

  public init(context: PluginContext, services: TranslateServices) {
    self.context = context
    self.services = services
    let languages =
      services.availableLanguages.isEmpty
      ? TranslationLanguage.defaults
      : services.availableLanguages
    self.availableLanguages = languages

    let savedSource = context.preference(String.self, forKey: Self.sourceLanguageKey)
    let savedTarget = context.preference(String.self, forKey: Self.targetLanguageKey)
    self.sourceLanguage =
      languages.first { $0.code == savedSource }
      ?? languages.first { $0.code == "en" }
      ?? languages[0]
    self.targetLanguage =
      languages.first { $0.code == savedTarget }
      ?? languages.first { $0.code == "pl" }
      ?? (languages.count > 1 ? languages[1] : languages[0])

    registerCommands()
  }

  /// Swaps source and target languages. Cancels any in-flight translation so stale output
  /// cannot overwrite the new pair, while keeping `lastResult` labeled with its original pair.
  public func swapLanguages() {
    guard !isStopped, context.isActive else { return }
    cancelInFlight()
    let oldSource = sourceLanguage
    let oldTarget = targetLanguage
    guard oldSource != oldTarget else { return }
    sourceLanguage = oldTarget
    targetLanguage = oldSource
    lastError = nil
  }

  public func openQuickInput() {
    guard !isStopped, context.isActive else { return }
    let initial = inputText
    let source = sourceLanguage
    let target = targetLanguage
    services.inputPanel.present(
      initialText: initial,
      source: source,
      target: target
    ) { [weak self] submitted in
      self?.translate(submitted)
    }
  }

  /// Reads the clipboard once on explicit user action and translates it. Never polls.
  public func translateClipboard() {
    guard !isStopped, context.isActive else { return }
    guard let raw = services.clipboard.readString() else {
      lastError = .clipboardEmpty
      return
    }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      lastError = .clipboardEmpty
      return
    }
    translate(trimmed)
  }

  public func translate(_ rawText: String) {
    guard !isStopped, context.isActive else { return }
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    inputText = trimmed
    lastError = nil

    guard !trimmed.isEmpty else {
      cancelInFlight()
      lastError = .emptyInput
      return
    }
    guard trimmed.count <= Self.maxInputLength else {
      cancelInFlight()
      lastError = .inputTooLong(limit: Self.maxInputLength)
      return
    }
    guard sourceLanguage.code != targetLanguage.code else {
      cancelInFlight()
      lastError = .sameLanguage
      return
    }

    cancelInFlight()
    generation &+= 1
    let activeGeneration = generation
    let source = sourceLanguage
    let target = targetLanguage
    let shouldLookupDictionary = Self.shouldLookupDictionary(trimmed)
    isTranslating = true

    inFlightTask = context.run { [weak self] in
      guard let self else { return }
      let status = await self.services.engine.status(from: source, to: target)
      guard !self.isStopped, self.context.isActive, self.generation == activeGeneration,
        !Task.isCancelled
      else {
        return
      }
      self.packStatus = status

      switch status {
      case .notInstalled:
        self.isTranslating = false
        self.lastError = .languagePackNotInstalled(
          source: source.displayName, target: target.displayName)
        return
      case .unsupported:
        self.isTranslating = false
        self.lastError = .unsupportedLanguagePair(
          source: source.displayName, target: target.displayName)
        return
      case .installed:
        break
      }

      do {
        let translated = try await self.services.engine.translate(
          text: trimmed, from: source, to: target)
        guard !self.isStopped, self.context.isActive, self.generation == activeGeneration,
          !Task.isCancelled
        else {
          return
        }
        let dictionaryEngine = self.services.dictionary
        let definition: String?
        if shouldLookupDictionary {
          definition = await Task.detached(priority: .userInitiated) {
            dictionaryEngine.define(trimmed)
          }.value
        } else {
          definition = nil
        }
        guard !self.isStopped, self.context.isActive, self.generation == activeGeneration,
          !Task.isCancelled
        else {
          return
        }

        let result = TranslationResult(
          sourceText: trimmed,
          translatedText: translated,
          sourceLanguage: source,
          targetLanguage: target,
          definition: definition,
          timestamp: self.services.now()
        )
        self.lastResult = result
        self.appendHistory(result)
        self.isTranslating = false
        self.inFlightTask = nil
      } catch let failure as TranslationFailure {
        guard !self.isStopped, self.context.isActive, self.generation == activeGeneration else {
          return
        }
        self.isTranslating = false
        self.inFlightTask = nil
        if failure != .cancelled {
          self.lastError = failure
        }
      } catch is CancellationError {
        // The engine can cancel on its own, not only through `cancelInFlight()`, which resets the
        // flag itself. Returning here without clearing it left the spinner and a disabled-looking
        // tab until the next translation.
        guard !self.isStopped, self.context.isActive, self.generation == activeGeneration else {
          return
        }
        self.isTranslating = false
        self.inFlightTask = nil
      } catch {
        guard !self.isStopped, self.context.isActive, self.generation == activeGeneration else {
          return
        }
        self.isTranslating = false
        self.inFlightTask = nil
        self.lastError = .engineFailed(error.localizedDescription)
      }
    }
  }

  public func copyResult() {
    guard !isStopped, context.isActive, let text = lastResult?.translatedText else { return }
    services.pasteboard.copy(text)
    lastCopiedText = text
  }

  public func copyHistoryEntry(_ entry: TranslationHistoryEntry) {
    guard !isStopped, context.isActive else { return }
    services.pasteboard.copy(entry.result.translatedText)
    lastCopiedText = entry.result.translatedText
  }

  public func clearHistory() {
    guard !isStopped, context.isActive else { return }
    history = []
  }

  /// Checks offline pack availability only when triggered by language change or user view appear.
  public func refreshPackStatus() {
    guard !isStopped, context.isActive else { return }
    statusGeneration &+= 1
    let activeStatusGen = statusGeneration
    let source = sourceLanguage
    let target = targetLanguage
    context.run { [weak self] in
      guard let self else { return }
      let status = await self.services.engine.status(from: source, to: target)
      guard !self.isStopped, self.context.isActive, self.statusGeneration == activeStatusGen else {
        return
      }
      self.packStatus = status
    }
  }

  public func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation &+= 1
    statusGeneration &+= 1
    inFlightTask?.cancel()
    inFlightTask = nil
    services.inputPanel.dismiss()
    isTranslating = false
    inputText = ""
    lastResult = nil
    lastError = nil
    packStatus = nil
    history = []
    lastCopiedText = nil
  }

  static func shouldLookupDictionary(_ trimmed: String) -> Bool {
    guard !trimmed.isEmpty, trimmed.count <= maxDictionaryTermLength else { return false }
    let words = trimmed.split(whereSeparator: { $0.isWhitespace })
    return !words.isEmpty && words.count <= maxDictionaryWordCount
  }

  private func cancelInFlight() {
    generation &+= 1
    inFlightTask?.cancel()
    inFlightTask = nil
    isTranslating = false
  }

  private func appendHistory(_ result: TranslationResult) {
    let entry = TranslationHistoryEntry(id: services.makeID(), result: result)
    var updated = [entry]
    for existing in history {
      if existing.result.sourceText == result.sourceText
        && existing.result.sourceLanguage == result.sourceLanguage
        && existing.result.targetLanguage == result.targetLanguage
      {
        continue
      }
      updated.append(existing)
      if updated.count >= Self.maxHistoryCount { break }
    }
    history = updated
  }

  private func persistLanguagePair() {
    try? context.setPreference(sourceLanguage.code, forKey: Self.sourceLanguageKey)
    try? context.setPreference(targetLanguage.code, forKey: Self.targetLanguageKey)
  }

  private func registerCommands() {
    context.setCommands([
      PluginCommand(
        key: TranslatePlugin.CommandKey.openInput,
        title: L10n.string("Translate Text…"),
        keywords: ["translate", "offline", "dictionary", "language"],
        systemImage: "translate"
      ) { [weak self] in
        self?.openQuickInput()
      },
      PluginCommand(
        key: TranslatePlugin.CommandKey.translateClipboard,
        title: L10n.string("Translate Clipboard"),
        keywords: ["translate", "clipboard", "paste", "offline"],
        systemImage: "doc.on.clipboard"
      ) { [weak self] in
        self?.translateClipboard()
      },
      PluginCommand(
        key: TranslatePlugin.CommandKey.swapLanguages,
        title: L10n.string("Swap Translation Languages"),
        keywords: ["swap", "languages", "translate"],
        systemImage: "arrow.left.arrow.right"
      ) { [weak self] in
        self?.swapLanguages()
      },
    ])
  }
}
