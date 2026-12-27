#if os(macOS)
  import AppKit
  import CoreServices
  import Foundation
  import Translation

  /// Offline `TranslationEngine` backed by Apple's native `Translation` framework.
  ///
  /// Uses only macOS 26.0+ offline APIs (`LanguageAvailability` and
  /// `TranslationSession(installedSource:target:)`). Never calls `prepareTranslation()`, so it
  /// never triggers network downloads or system download sheets.
  ///
  /// `TranslationSession` is non-`Sendable` and its `translate(_:)` method is `@concurrent`
  /// under Swift 6 region isolation, so each call keeps its session strictly local to the
  /// request region without `@unchecked Sendable`. Cancellation is enforced cooperatively via
  /// `Task.checkCancellation()` before and after awaiting `translate(_:)`.
  struct AppleTranslationEngine: TranslationEngine {
    func status(from source: TranslationLanguage, to target: TranslationLanguage) async
      -> LanguagePackStatus
    {
      let availability = LanguageAvailability()
      let sourceLang = Locale.Language(identifier: source.code)
      let targetLang = Locale.Language(identifier: target.code)
      switch await availability.status(from: sourceLang, to: targetLang) {
      case .installed:
        return .installed
      case .supported:
        return .notInstalled
      case .unsupported:
        return .unsupported
      @unknown default:
        return .unsupported
      }
    }

    func translate(
      text: String,
      from source: TranslationLanguage,
      to target: TranslationLanguage
    ) async throws -> String {
      try Task.checkCancellation()
      let sourceLang = Locale.Language(identifier: source.code)
      let targetLang = Locale.Language(identifier: target.code)
      let session = TranslationSession(installedSource: sourceLang, target: targetLang)

      do {
        let response = try await session.translate(text)
        try Task.checkCancellation()
        return response.targetText
      } catch is CancellationError {
        throw TranslationFailure.cancelled
      } catch TranslationError.notInstalled {
        throw TranslationFailure.languagePackNotInstalled(
          source: source.displayName, target: target.displayName)
      } catch TranslationError.unsupportedLanguagePairing,
        TranslationError.unsupportedSourceLanguage,
        TranslationError.unsupportedTargetLanguage
      {
        throw TranslationFailure.unsupportedLanguagePair(
          source: source.displayName, target: target.displayName)
      } catch TranslationError.unableToIdentifyLanguage {
        throw TranslationFailure.unableToIdentifyLanguage
      } catch TranslationError.alreadyCancelled {
        throw TranslationFailure.cancelled
      } catch TranslationError.nothingToTranslate {
        throw TranslationFailure.emptyInput
      } catch {
        throw TranslationFailure.engineFailed(error.localizedDescription)
      }
    }
  }

  /// Offline dictionary lookup via CoreServices `DCSCopyTextDefinition`.
  ///
  /// Uses the user's active macOS system dictionaries regardless of translation language pair.
  struct MacDictionaryLookup: DictionaryLookup {
    func define(_ term: String) -> String? {
      let nsString = term as NSString
      guard nsString.length > 0 else { return nil }
      let range = CFRange(location: 0, length: nsString.length)
      guard let cfDefinition = DCSCopyTextDefinition(nil, term as CFString, range) else {
        return nil
      }
      let definition = cfDefinition.takeRetainedValue() as String
      let trimmed = definition.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
  }

  @MainActor
  final class MacTranslateClipboardReader: TranslateClipboardReader {
    func readString() -> String? {
      NSPasteboard.general.string(forType: .string)
    }
  }

  @MainActor
  final class MacTranslatePasteboardWriter: TranslatePasteboardWriter {
    func copy(_ text: String) {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
    }
  }
#endif
