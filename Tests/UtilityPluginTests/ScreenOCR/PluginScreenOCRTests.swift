import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginClipboardOCR

@MainActor
struct PluginScreenOCRTests {
  private let hub = NotchRig(store: InMemoryStore())
  private let id = ClipboardOCRPlugin.manifest.id
  private let clock = FakeClipboardClock()
  private let screen: ScreenOCRFakes
  private let clipboard: FakeClipboardEnvironment

  init(permissionGranted: Bool = true) throws {
    let screen = ScreenOCRFakes(permissionGranted: permissionGranted)
    let (services, fakes) = makeFakeClipboardServices(clock: clock, screenOCR: screen)
    self.screen = screen
    clipboard = fakes
    try hub.plugins.register(ClipboardOCRPlugin.self) { ClipboardOCRPlugin(services: services) }
  }

  private func plugin() throws -> ClipboardOCRPlugin {
    try #require(hub.plugins.activePlugin(id) as? ClipboardOCRPlugin)
  }

  private func clipboardModel() throws -> ClipboardOCRModel {
    try #require(plugin().model)
  }

  private func screenModel() throws -> ScreenOCRModel {
    try clipboardModel().screenOCR
  }

  private func commandKeys() -> Set<String> {
    Set(hub.commands.search("").map(\.id.key))
  }

  private func perform(_ key: String) {
    #expect(hub.commands.perform(ContributionID(plugin: id, key: key)))
  }

  private var activityTexts: [String] {
    hub.activities.ranked.compactMap { published in
      if case .text(let text) = published.activity.content { text } else { nil }
    }
  }

  /// Runs the whole flow up to a recognised result.
  private func recognizeSample(
    selection: ScreenOCRSelection = .screenOCRSample
  ) async throws {
    let settleSleeps = settleSleepCount
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    screen.selector.complete(selection)
    try await wait { settleSleepCount > settleSleeps }
    await clock.advance(by: ScreenOCRModel.captureSettleDelay)
    try await wait { !(try! screenModel().state.isBusy) }
  }

  /// How many times the model has waited for the overlay to leave the screen before capturing.
  private var settleSleepCount: Int {
    clock.recordedSleepDurations.filter { $0 == ScreenOCRModel.captureSettleDelay }.count
  }

  // MARK: Start-up and lifecycle

  @Test func startingDoesNothingAndOffersTheCommand() async throws {
    await settle()
    #expect(screen.permission.requestCount == 0)
    #expect(screen.selector.hideFlags.isEmpty)
    #expect(screen.capturer.selections.isEmpty)
    #expect(try screenModel().state == .idle)
    #expect(commandKeys().contains(ScreenOCRModel.startCommandKey))
    #expect(!commandKeys().contains(ScreenOCRModel.cancelCommandKey))
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func theCommandAppearsInThePaletteByItsTitle() {
    let titles = hub.commands.search("screen").map(\.command.title)
    #expect(titles.contains("Recognize Text from Screen"))
  }

  @Test func disablingWhileSelectingClosesTheOverlayAndForgetsTheRun() async throws {
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    #expect(try screenModel().state == .selecting)

    hub.plugins.setEnabled(false, for: id)
    #expect(!screen.selector.isShowing)
    #expect(screen.selector.dismissCount >= 1)
    #expect(commandKeys().isEmpty)

    await settle()
    #expect(screen.capturer.selections.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func disablingWhileRecognizingReleasesTheImageAndDropsTheResult() async throws {
    screen.recognizer.gate.close()
    let settleSleeps = settleSleepCount
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    screen.selector.complete(.screenOCRSample)
    try await wait { settleSleepCount > settleSleeps }
    await clock.advance(by: ScreenOCRModel.captureSettleDelay)
    try await wait { screen.recognizer.gate.waiterCount == 1 }
    let image = try #require(screen.capturer.images.first)
    #expect(!image.isReleased)

    weak var weakModel: ScreenOCRModel?
    do { weakModel = try screenModel() }
    hub.plugins.setEnabled(false, for: id)
    await settle()
    try await wait { image.isReleased }

    #expect(image.isReleased)
    #expect(screen.recognizer.gate.cancelledCount == 1)
    #expect(hub.activities.ranked.isEmpty)
    #expect(clipboard.pasteboard.writtenStrings.isEmpty)
    #expect(weakModel == nil)
  }

  // MARK: Happy path

  @Test func recognizesTheSelectedAreaAndKeepsTheClipboardUntouched() async throws {
    screen.recognizer.setResult(
      .success(OCRResult(text: " First line \n\nSecond line", lineCount: 2, languages: [])))
    try await recognizeSample()

    let model = try screenModel()
    guard case .result(let text) = model.state else {
      Issue.record("Expected a result, got \(model.state)")
      return
    }
    #expect(text.text == "First line\nSecond line")
    #expect(text.lineCount == 2)
    #expect(model.displayText == "First line\nSecond line")
    #expect(clipboard.pasteboard.writtenStrings.isEmpty)
    #expect(screen.permission.requestCount == 0)

    let captured = try #require(screen.capturer.selections.first)
    #expect(captured.sourceRect == ScreenOCRSelection.screenOCRSample.sourceRect)
    #expect(captured.pixelWidth == 400)
    let image = try #require(screen.capturer.images.first)
    #expect(image.isReleased)
    #expect(screen.recognizer.imageWasReleasedOnEntry == [false])
    #expect(screen.recognizer.languages == [["pl-PL", "en-US"]])
    #expect(commandKeys().contains(ScreenOCRModel.copyCommandKey))
    #expect(activityTexts == ["2 lines recognized"])
  }

  @Test func recognitionFollowsTheLanguagePresetOfTheSettings() async throws {
    try clipboardModel().configuration.ocrLanguagePreset = .polishOnly
    try await recognizeSample()
    #expect(screen.recognizer.languages == [["pl-PL"]])
  }

  @Test func copyWritesTheShownTextOnceAndEndsTheActivity() async throws {
    screen.recognizer.setResult(
      .success(OCRResult(text: "inter-\nnational\ntrade", lineCount: 3, languages: [])))
    try await recognizeSample()
    let model = try screenModel()
    #expect(clipboard.pasteboard.writtenStrings.isEmpty)

    model.joinsLines = true
    #expect(model.displayText == "international trade")
    model.copy()

    #expect(clipboard.pasteboard.writtenStrings == ["international trade"])
    #expect(model.isCopied)
    #expect(hub.activities.ranked.isEmpty)
    #expect(try clipboardModel().notice == "Copied screen text.")

    // The write is ours: the history must not capture it as a new entry.
    try clipboardModel().checkPasteboardNow()
    #expect(try clipboardModel().items.isEmpty)

    model.joinsLines = false
    #expect(!model.isCopied)
  }

  @Test func copyCommandAndActivityActionPutTheTextOnTheClipboard() async throws {
    try await recognizeSample()
    let published = try #require(hub.activities.ranked.first)
    let action = try #require(published.activity.action)
    #expect(action.commandKey == ScreenOCRModel.copyCommandKey)
    #expect(hub.performAction(of: published))
    #expect(clipboard.pasteboard.writtenStrings == ["Hello\nworld"])
  }

  @Test func theResultActivityEndsByItself() async throws {
    try await recognizeSample()
    #expect(!hub.activities.ranked.isEmpty)
    await clock.advance(by: ScreenOCRModel.resultActivityLifetime + 1)
    #expect(hub.activities.ranked.isEmpty)
    #expect(try screenModel().displayText == "Hello\nworld")
  }

  @Test func dismissingForgetsTheTextAndTheCommands() async throws {
    try await recognizeSample()
    let model = try screenModel()
    model.dismiss()
    #expect(model.state == .idle)
    #expect(model.displayText == nil)
    #expect(!commandKeys().contains(ScreenOCRModel.copyCommandKey))
    #expect(hub.activities.ranked.isEmpty)
    model.copy()
    #expect(clipboard.pasteboard.writtenStrings.isEmpty)
  }

  // MARK: Privacy of the overlay

  @Test func theOverlayFollowsTheHostHideFromScreenCaptureSetting() async throws {
    screen.hidesFromScreenCapture = true
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    screen.selector.complete(nil)
    try await wait { !screen.selector.isShowing }
    screen.hidesFromScreenCapture = false
    try await wait { (try? screenModel().state) == .idle }
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    #expect(screen.selector.hideFlags == [true, false])
  }

  // MARK: Cancelling

  @Test func escapeInTheOverlayEndsTheRunQuietly() async throws {
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    #expect(commandKeys().contains(ScreenOCRModel.cancelCommandKey))
    screen.selector.complete(nil)
    try await wait { (try? screenModel().state) == .idle }

    #expect(try screenModel().state == .idle)
    #expect(screen.capturer.selections.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(!commandKeys().contains(ScreenOCRModel.cancelCommandKey))
  }

  @Test func cancellingFromTheCommandDismissesTheOverlay() async throws {
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    perform(ScreenOCRModel.cancelCommandKey)
    #expect(!screen.selector.isShowing)
    #expect(try screenModel().state == .idle)
    await settle()
    #expect(screen.capturer.selections.isEmpty)
  }

  @Test func cancellingWhileRecognizingDropsTheResultAndReleasesTheImage() async throws {
    screen.recognizer.gate.close()
    let settleSleeps = settleSleepCount
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    screen.selector.complete(.screenOCRSample)
    try await wait { settleSleepCount > settleSleeps }
    await clock.advance(by: ScreenOCRModel.captureSettleDelay)
    try await wait { screen.recognizer.gate.waiterCount == 1 }
    let image = try #require(screen.capturer.images.first)

    try screenModel().cancel()
    try await wait { image.isReleased }
    #expect(image.isReleased)
    #expect(try screenModel().state == .idle)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func aCaptureThatFinishesAfterCancellingIsStillReleased() async throws {
    screen.capturer.setIgnoresCancellation(true)
    screen.capturer.gate.close()
    let settleSleeps = settleSleepCount
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    screen.selector.complete(.screenOCRSample)
    try await wait { settleSleepCount > settleSleeps }
    await clock.advance(by: ScreenOCRModel.captureSettleDelay)
    try await wait { screen.capturer.gate.waiterCount == 1 }

    try screenModel().cancel()
    screen.capturer.gate.open()
    try await wait { !screen.capturer.images.isEmpty }
    let image = try #require(screen.capturer.images.first)
    try await wait { image.isReleased }

    #expect(image.isReleased)
    #expect(screen.recognizer.languages.isEmpty)
    #expect(try screenModel().state == .idle)
  }

  @Test func startingAgainReplacesTheRunInProgress() async throws {
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.isShowing }
    perform(ScreenOCRModel.startCommandKey)
    try await wait { screen.selector.hideFlags.count == 2 }
    #expect(screen.selector.dismissCount >= 1)
    #expect(screen.selector.isShowing)
    #expect(try screenModel().state == .selecting)
    screen.selector.complete(nil)
    try await wait { (try? screenModel().state) == .idle }
    #expect(screen.capturer.selections.isEmpty)
  }

  // MARK: Permission

  @Test func missingPermissionIsRequestedOnlyAfterTheUserTriggersAndDeniedShowsHelp() async throws {
    let denied = try PluginScreenOCRTests(permissionGranted: false)
    await settle()
    #expect(denied.screen.permission.requestCount == 0)

    denied.perform(ScreenOCRModel.startCommandKey)
    try await wait { (try? denied.screenModel().state) == .failed(.permissionDenied) }

    #expect(denied.screen.permission.requestCount == 1)
    #expect(try denied.screenModel().state == .failed(.permissionDenied))
    #expect(denied.screen.selector.hideFlags.isEmpty)
    #expect(denied.screen.capturer.selections.isEmpty)
    #expect(denied.commandKeys().contains(ScreenOCRModel.settingsCommandKey))
    let settingsAction = try #require(denied.hub.activities.ranked.first?.activity.action)
    #expect(settingsAction.commandKey == ScreenOCRModel.settingsCommandKey)

    denied.perform(ScreenOCRModel.settingsCommandKey)
    #expect(denied.screen.systemSettings.openCount == 1)
    #expect(denied.hub.activities.ranked.isEmpty)
  }

  @Test func theSystemPromptGrantingAccessContinuesToTheSelection() async throws {
    let prompted = try PluginScreenOCRTests(permissionGranted: false)
    prompted.screen.permission.grantsOnRequest = true
    prompted.perform(ScreenOCRModel.startCommandKey)
    try await wait { prompted.screen.selector.isShowing }
    #expect(prompted.screen.permission.requestCount == 1)
    #expect(try prompted.screenModel().state == .selecting)
  }

  @Test func tryingAgainAfterAllowingSkipsThePromptAndOpensTheOverlay() async throws {
    let later = try PluginScreenOCRTests(permissionGranted: false)
    later.perform(ScreenOCRModel.startCommandKey)
    try await wait { (try? later.screenModel().state) == .failed(.permissionDenied) }

    later.screen.permission.granted = true
    try later.screenModel().recognizeFromScreen()
    try await wait { later.screen.selector.isShowing }
    #expect(later.screen.permission.requestCount == 1)
    #expect(try later.screenModel().state == .selecting)
  }

  @Test func triggeringAgainWhileThePromptIsOpenDoesNotStackAnotherRequest() async throws {
    let prompted = try PluginScreenOCRTests(permissionGranted: false)
    prompted.screen.permission.gate.close()
    prompted.perform(ScreenOCRModel.startCommandKey)
    try await wait { prompted.screen.permission.gate.waiterCount == 1 }

    prompted.perform(ScreenOCRModel.startCommandKey)
    await settle()
    #expect(prompted.screen.permission.requestCount == 1)
    #expect(try prompted.screenModel().state == .requestingPermission)
    prompted.screen.permission.gate.open()
    try await wait { (try? prompted.screenModel().state) == .failed(.permissionDenied) }
    #expect(prompted.screen.permission.requestCount == 1)
  }

  @Test func disablingWhileThePromptIsOpenDiscardsTheGrant() async throws {
    let prompted = try PluginScreenOCRTests(permissionGranted: false)
    prompted.screen.permission.grantsOnRequest = true
    prompted.screen.permission.gate.close()
    prompted.perform(ScreenOCRModel.startCommandKey)
    try await wait { prompted.screen.permission.gate.waiterCount == 1 }
    #expect(try prompted.screenModel().state == .requestingPermission)

    prompted.hub.plugins.setEnabled(false, for: prompted.id)
    prompted.screen.permission.gate.open()
    await settle()

    #expect(prompted.screen.selector.hideFlags.isEmpty)
    #expect(prompted.hub.activities.ranked.isEmpty)
  }

  // MARK: Errors

  @Test func captureErrorsAreMappedAndNeverLeaveAnImageBehind() async throws {
    screen.capturer.setError(ScreenOCRFailure.permissionDenied)
    try await recognizeSample()
    #expect(try screenModel().state == .failed(.permissionDenied))
    #expect(screen.capturer.images.isEmpty)
    #expect(screen.recognizer.languages.isEmpty)
  }

  @Test func recognitionErrorsAreMapped() async throws {
    screen.recognizer.setResult(.failure(OCRError.noTextFound))
    try await recognizeSample()
    #expect(try screenModel().state == .failed(.noTextFound))
    #expect(activityTexts == ["No text found"])
    #expect(screen.capturer.images.count == 1)
    #expect(screen.capturer.images.allSatisfy { $0.isReleased })
  }

  @Test func textThatIsOnlyWhitespaceCountsAsNoText() async throws {
    screen.recognizer.setText("  \n \t ")
    try await recognizeSample()
    #expect(try screenModel().state == .failed(.noTextFound))
    #expect(try screenModel().displayText == nil)
  }

  @Test func otherFailuresReportAGenericActivityAndAllowTryingAgain() async throws {
    struct Broken: Error, LocalizedError { var errorDescription: String? { "broken" } }
    screen.recognizer.setResult(.failure(Broken()))
    try await recognizeSample()
    #expect(try screenModel().state == .failed(.recognitionFailed("broken")))
    #expect(activityTexts == ["Recognition failed"])

    screen.recognizer.setText("Recovered")
    try await recognizeSample()
    #expect(try screenModel().displayText == "Recovered")
  }
}
