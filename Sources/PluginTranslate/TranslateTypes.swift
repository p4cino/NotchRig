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

  public static let english = TranslationLanguage(code: "en", displayName: "English")
  public static let polish = TranslationLanguage(code: "pl", displayName: "Polish")
  public static let german = TranslationLanguage(code: "de", displayName: "German")
  public static let french = TranslationLanguage(code: "fr", displayName: "French")
  public static let spanish = TranslationLanguage(code: "es", displayName: "Spanish")
  public static let italian = TranslationLanguage(code: "it", displayName: "Italian")
  public static let portuguese = TranslationLanguage(code: "pt", displayName: "Portuguese")
  public static let dutch = TranslationLanguage(code: "nl", displayName: "Dutch")
  public static let japanese = TranslationLanguage(code: "ja", displayName: "Japanese")
  public static let korean = TranslationLanguage(code: "ko", displayName: "Korean")
  public static let chineseSimplified = TranslationLanguage(
    code: "zh-Hans", displayName: "Chinese (Simplified)")
  public static let ukrainian = TranslationLanguage(code: "uk", displayName: "Ukrainian")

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
      "Enter text to translate."
    case .inputTooLong(let limit):
      "Text exceeds the \(limit)-character offline limit."
    case .sameLanguage:
      "Choose two different languages."
    case .clipboardEmpty:
      "Clipboard does not contain any text."
    case .languagePackNotInstalled(let source, let target):
      "Offline pack for \(source) → \(target) is not installed. Download it in System Settings › General › Language & Region › Translation Languages."
    case .unsupportedLanguagePair(let source, let target):
      "Offline translation from \(source) to \(target) is not supported."
    case .unableToIdentifyLanguage:
      "Could not identify the source language offline."
    case .cancelled:
      "Translation cancelled."
    case .engineFailed(let detail):
      detail.isEmpty ? "Offline translation failed." : detail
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
