import Foundation

/// Language option for offline translation.
public struct TranslationLanguage: Identifiable, Hashable, Codable, Sendable {
  public let code: String
  public let displayName: String

  public var id: String { code }

  public init(code: String, displayName: String) {
    self.code = code
    self.displayName = displayName
  }

  public static let english = TranslationLanguage(code: "en", displayName: L10n.string("English"))
  public static let polish = TranslationLanguage(code: "pl", displayName: L10n.string("Polish"))
  public static let german = TranslationLanguage(code: "de", displayName: L10n.string("German"))
  public static let french = TranslationLanguage(code: "fr", displayName: L10n.string("French"))
  public static let spanish = TranslationLanguage(code: "es", displayName: L10n.string("Spanish"))
  public static let italian = TranslationLanguage(code: "it", displayName: L10n.string("Italian"))
  public static let portuguese = TranslationLanguage(
    code: "pt", displayName: L10n.string("Portuguese"))
  public static let dutch = TranslationLanguage(code: "nl", displayName: L10n.string("Dutch"))
  public static let japanese = TranslationLanguage(code: "ja", displayName: L10n.string("Japanese"))
  public static let korean = TranslationLanguage(code: "ko", displayName: L10n.string("Korean"))
  public static let chineseSimplified = TranslationLanguage(
    code: "zh-Hans", displayName: L10n.string("Chinese (Simplified)"))
  public static let ukrainian = TranslationLanguage(
    code: "uk", displayName: L10n.string("Ukrainian"))

  public static let defaults: [TranslationLanguage] = [
    .english, .polish, .german, .french, .spanish, .italian,
    .portuguese, .dutch, .japanese, .korean, .chineseSimplified, .ukrainian,
  ]
}

/// Offline availability status of a translation language pair.
public enum LanguagePackStatus: Equatable, Sendable {
  case installed
  case notInstalled
  case unsupported
}

/// Errors produced during offline translation.
public enum TranslationFailure: Error, Equatable, Sendable, LocalizedError {
  case emptyInput
  case inputTooLong(limit: Int)
  case sameLanguage
  case clipboardEmpty
  case languagePackNotInstalled(source: String, target: String)
  case unsupportedLanguagePair(source: String, target: String)
  case unableToIdentifyLanguage
  case cancelled
  case engineFailed(String)

  public var errorDescription: String? {
    switch self {
    case .emptyInput:
      L10n.string("Enter text to translate.")
    case .inputTooLong(let limit):
      L10n.format("Text exceeds the %@-character offline limit.", String(limit))
    case .sameLanguage:
      L10n.string("Choose two different languages.")
    case .clipboardEmpty:
      L10n.string("Clipboard does not contain any text.")
    case .languagePackNotInstalled(let source, let target):
      L10n.format(
        "Offline pack for %1$@ → %2$@ is not installed. Download it in System Settings › General › Language & Region › Translation Languages.",
        source, target)
    case .unsupportedLanguagePair(let source, let target):
      L10n.format("Offline translation from %1$@ to %2$@ is not supported.", source, target)
    case .unableToIdentifyLanguage:
      L10n.string("Could not identify the source language offline.")
    case .cancelled:
      L10n.string("Translation cancelled.")
    case .engineFailed(let detail):
      detail.isEmpty ? L10n.string("Offline translation failed.") : detail
    }
  }
}

/// Completed offline translation result.
public struct TranslationResult: Equatable, Sendable {
  public let sourceText: String
  public let translatedText: String
  public let sourceLanguage: TranslationLanguage
  public let targetLanguage: TranslationLanguage
  public let definition: String?
  public let timestamp: Date

  public init(
    sourceText: String,
    translatedText: String,
    sourceLanguage: TranslationLanguage,
    targetLanguage: TranslationLanguage,
    definition: String?,
    timestamp: Date
  ) {
    self.sourceText = sourceText
    self.translatedText = translatedText
    self.sourceLanguage = sourceLanguage
    self.targetLanguage = targetLanguage
    self.definition = definition
    self.timestamp = timestamp
  }
}

/// Bounded in-memory translation history entry. Never persisted to disk and cleared on `stop()`.
public struct TranslationHistoryEntry: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let result: TranslationResult

  public init(id: UUID, result: TranslationResult) {
    self.id = id
    self.result = result
  }
}
