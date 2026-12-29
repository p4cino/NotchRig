import Foundation
import NotchCore
import NotchPluginSDK
import Testing

@testable import PluginTranslate

@Suite("Translate model, offline language packs, and lifecycle")
@MainActor
struct TranslateModelTests {
  @Test func manifestHasNoPermissionsAndNoClipboardPollingAtStart() async throws {
    let fixture = try TranslateFixture()
    #expect(TranslatePlugin.manifest.permissions.isEmpty)
    #expect(!TranslatePlugin.manifest.isEnabledByDefault)
    #expect(TranslatePlugin.manifest.tabGroup == .tools)

    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    _ = try fixture.model()
    await fixture.awaitIdle()

    #expect(fixture.clipboard.readCount == 0)
    #expect(await fixture.engineState.translateCalls.isEmpty)
  }

  @Test func swapLanguagesPersistsPairAndKeepsExistingResultLabeled() async throws {
    let fixture = try TranslateFixture()
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.sourceLanguage = .english
    model.targetLanguage = .german
    await fixture.engineState.setTranslatedText("Hallo")
    model.translate("Hello")
    await fixture.awaitIdle()

    #expect(model.lastResult?.sourceLanguage == .english)
    #expect(model.lastResult?.targetLanguage == .german)

    model.swapLanguages()
    #expect(model.sourceLanguage == .german)
    #expect(model.targetLanguage == .english)
    #expect(model.lastResult?.sourceLanguage == .english)
    #expect(model.lastResult?.targetLanguage == .german)
    #expect(
      fixture.store.value(String.self, forKey: "plugin.\(fixture.id).sourceLanguageCode") == "de")
    #expect(
      fixture.store.value(String.self, forKey: "plugin.\(fixture.id).targetLanguageCode") == "en")
  }

  @Test func missingLanguagePackAndTOCTOUErrorsAreHandledCleanly() async throws {
    let fixture = try TranslateFixture()
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    await fixture.engineState.setStatus(.notInstalled)
    model.translate("Hello")
    await fixture.awaitIdle()

    #expect(
      model.lastError
        == .languagePackNotInstalled(source: "English", target: "Polish"))
    #expect(await fixture.engineState.translateCalls.isEmpty)

    // Unsupported pair
    await fixture.engineState.setStatus(.unsupported)
    model.translate("Hello")
    await fixture.awaitIdle()
    #expect(
      model.lastError
        == .unsupportedLanguagePair(source: "English", target: "Polish"))

    // TOCTOU: status reports installed, then translate throws notInstalled
    await fixture.engineState.setStatus(.installed)
    await fixture.engineState.setError(
      TranslationFailure.languagePackNotInstalled(source: "English", target: "Polish"))
    model.translate("Hello")
    await fixture.awaitIdle()
    #expect(
      model.lastError
        == .languagePackNotInstalled(source: "English", target: "Polish"))
    #expect(fixture.dictionaryLog.recorded.isEmpty)
  }

  @Test func dictionaryLookupRunsOnlyForShortTerms() async throws {
    let fixture = try TranslateFixture(dictionaryDefinition: "greeting")
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.translate("hello")
    await fixture.awaitIdle()
    #expect(model.lastResult?.definition == "greeting")
    #expect(fixture.dictionaryLog.recorded == ["hello"])

    let sentence = "this is a longer sentence that should skip dictionary lookup"
    model.translate(sentence)
    await fixture.awaitIdle()
    #expect(model.lastResult?.definition == nil)
    #expect(fixture.dictionaryLog.recorded == ["hello"])
  }

  @Test func validationRejectsEmptyWhitespaceOversizedAndSameLanguage() async throws {
    let fixture = try TranslateFixture()
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.translate("   \n  ")
    #expect(model.lastError == .emptyInput)

    model.translate(String(repeating: "a", count: TranslateModel.maxInputLength + 1))
    #expect(model.lastError == .inputTooLong(limit: TranslateModel.maxInputLength))

    model.targetLanguage = model.sourceLanguage
    model.translate("hello")
    #expect(model.lastError == .sameLanguage)

    fixture.clipboard.value = nil
    model.translateClipboard()
    #expect(model.lastError == .clipboardEmpty)
    #expect(fixture.clipboard.readCount == 1)

    fixture.clipboard.value = "   "
    model.translateClipboard()
    #expect(model.lastError == .clipboardEmpty)
    #expect(fixture.clipboard.readCount == 2)
  }

  @Test func historyIsBoundedAndClearedOnStopAndPanelIsDismissed() async throws {
    let fixture = try TranslateFixture()
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.openQuickInput()
    #expect(fixture.panel.presentCount == 1)

    for i in 0..<(TranslateModel.maxHistoryCount + 5) {
      await fixture.engineState.setTranslatedText("t-\(i)")
      model.translate("word\(i)")
      await fixture.awaitIdle()
    }
    #expect(model.history.count == TranslateModel.maxHistoryCount)
    #expect(model.history.first?.result.translatedText == "t-\(TranslateModel.maxHistoryCount + 4)")

    model.copyResult()
    #expect(fixture.pasteboard.copied.last == "t-\(TranslateModel.maxHistoryCount + 4)")

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    #expect(fixture.panel.dismissCount == 1)
    #expect(model.history.isEmpty)
    #expect(model.lastResult == nil)
    #expect(model.inputText.isEmpty)
  }

  @Test func stopDropsLateTranslationResult() async throws {
    let fixture = try TranslateFixture()
    await fixture.engineState.setHoldsTranslate(true)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.translate("secret")
    await fixture.awaitIdle()

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    await fixture.engineState.finishHeld(with: "sekret")
    await fixture.awaitIdle()

    #expect(model.lastResult == nil)
    #expect(model.history.isEmpty)
  }
}
