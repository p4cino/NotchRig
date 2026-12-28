import Foundation
import Testing

@testable import PluginClipboardOCR

struct ScreenOCRGeometryTests {
  private let retina = ScreenOCRDisplay(id: 7, width: 1_512, height: 982, scale: 2)
  private let standard = ScreenOCRDisplay(id: 9, width: 1_920, height: 1_080, scale: 1)

  @Test func normalizesCornersDraggedInAnyDirection() {
    let expected = ScreenOCRRect(x: 10, y: 20, width: 100, height: 40)
    let forward = ScreenOCRGeometry.normalizedRect(
      from: ScreenOCRPoint(x: 10, y: 20), to: ScreenOCRPoint(x: 110, y: 60),
      width: 500, height: 500)
    let backward = ScreenOCRGeometry.normalizedRect(
      from: ScreenOCRPoint(x: 110, y: 60), to: ScreenOCRPoint(x: 10, y: 20),
      width: 500, height: 500)
    let mixed = ScreenOCRGeometry.normalizedRect(
      from: ScreenOCRPoint(x: 110, y: 20), to: ScreenOCRPoint(x: 10, y: 60),
      width: 500, height: 500)
    #expect(forward == expected)
    #expect(backward == expected)
    #expect(mixed == expected)
  }

  @Test func clampsADragThatLeavesTheDisplay() {
    let rect = ScreenOCRGeometry.normalizedRect(
      from: ScreenOCRPoint(x: -40, y: 300), to: ScreenOCRPoint(x: 900, y: 1_200),
      width: 800, height: 600)
    #expect(rect == ScreenOCRRect(x: 0, y: 300, width: 800, height: 300))
  }

  @Test func retinaSelectionDoublesThePixelSize() throws {
    let selection = try ScreenOCRGeometry.selection(
      dragFrom: ScreenOCRPoint(x: 100, y: 50), to: ScreenOCRPoint(x: 300, y: 130), on: retina
    ).get()
    #expect(selection.displayID == 7)
    #expect(selection.sourceRect == ScreenOCRRect(x: 100, y: 50, width: 200, height: 80))
    #expect(selection.scale == 2)
    #expect(selection.pixelWidth == 400)
    #expect(selection.pixelHeight == 160)
    #expect(selection.excludedWindowIDs.isEmpty)
  }

  @Test func standardDisplayKeepsPointsAsPixels() throws {
    let selection = try ScreenOCRGeometry.selection(
      dragFrom: ScreenOCRPoint(x: 0, y: 0), to: ScreenOCRPoint(x: 640, y: 480), on: standard
    ).get()
    #expect(selection.displayID == 9)
    #expect(selection.pixelWidth == 640)
    #expect(selection.pixelHeight == 480)
  }

  @Test func fractionalScalesRoundToWholePixels() {
    let size = ScreenOCRGeometry.pixelSize(
      of: ScreenOCRRect(x: 0, y: 0, width: 101, height: 33), scale: 1.5)
    #expect(size.width == 152)
    #expect(size.height == 50)
  }

  @Test func tooSmallSelectionIsRejected() {
    let click = ScreenOCRGeometry.selection(
      dragFrom: ScreenOCRPoint(x: 50, y: 50), to: ScreenOCRPoint(x: 50, y: 50), on: retina)
    let sliver = ScreenOCRGeometry.selection(
      dragFrom: ScreenOCRPoint(x: 50, y: 50), to: ScreenOCRPoint(x: 400, y: 54), on: retina)
    #expect(click == .failure(.tooSmall))
    #expect(sliver == .failure(.tooSmall))
  }

  @Test func selectionAtTheMinimumSideIsAccepted() throws {
    let selection = try ScreenOCRGeometry.selection(
      dragFrom: ScreenOCRPoint(x: 10, y: 10), to: ScreenOCRPoint(x: 18, y: 18), on: standard
    ).get()
    #expect(selection.pixelWidth == 8)
  }

  @Test func invalidDisplayAndNonFinitePointsAreRejected() {
    let broken = ScreenOCRDisplay(id: 1, width: 0, height: 100, scale: 2)
    let noScale = ScreenOCRDisplay(id: 1, width: 100, height: 100, scale: 0)
    #expect(
      ScreenOCRGeometry.selection(
        dragFrom: ScreenOCRPoint(x: 0, y: 0), to: ScreenOCRPoint(x: 50, y: 50), on: broken)
        == .failure(.invalidDisplay))
    #expect(
      ScreenOCRGeometry.selection(
        dragFrom: ScreenOCRPoint(x: 0, y: 0), to: ScreenOCRPoint(x: 50, y: 50), on: noScale)
        == .failure(.invalidDisplay))
    #expect(
      ScreenOCRGeometry.selection(
        dragFrom: ScreenOCRPoint(x: .nan, y: 0), to: ScreenOCRPoint(x: 50, y: 50), on: standard)
        == .failure(.tooSmall))
  }

  @Test func hugeOutputIsScaledDownToTheSafetyLimits() {
    let size = ScreenOCRGeometry.pixelSize(
      of: ScreenOCRRect(x: 0, y: 0, width: 12_000, height: 9_000), scale: 2)
    #expect(size.width <= ScreenOCRGeometry.maximumSidePixels)
    #expect(size.height <= ScreenOCRGeometry.maximumSidePixels)
    #expect(size.width * size.height <= ScreenOCRGeometry.maximumPixelCount)
    #expect(size.width > 0 && size.height > 0)
    let ratio = Double(size.width) / Double(size.height)
    #expect(abs(ratio - 12_000.0 / 9_000.0) < 0.01)
  }
}

struct ScreenOCRTextProcessorTests {
  @Test func trimsLinesAndDropsEmptyOnes() throws {
    let text = try #require(
      ScreenOCRTextProcessor.process(lines: ["  Hello  ", "", "   ", "world\t"]))
    #expect(text.text == "Hello\nworld")
    #expect(text.lineCount == 2)
  }

  @Test func splitsEmbeddedNewlinesAndNormalizesLineEndings() throws {
    let text = try #require(ScreenOCRTextProcessor.process(lines: ["one\r\ntwo\rthree\nfour"]))
    #expect(text.text == "one\ntwo\nthree\nfour")
    #expect(text.lineCount == 4)
  }

  @Test func removesControlCharactersButKeepsTabsAndPolishLetters() throws {
    let text = try #require(ScreenOCRTextProcessor.process(lines: ["zażółć\u{0007} gęślą\tjaźń"]))
    #expect(text.text == "zażółć gęślą\tjaźń")
  }

  @Test func nothingReadableGivesNil() {
    #expect(ScreenOCRTextProcessor.process(lines: []) == nil)
    #expect(ScreenOCRTextProcessor.process(lines: ["", " \n ", "\u{0007}"]) == nil)
  }

  @Test func boundsTheTotalLength() throws {
    let long = String(repeating: "a", count: ScreenOCRTextProcessor.maximumCharacters + 500)
    let text = try #require(ScreenOCRTextProcessor.process(lines: [long, "never reached"]))
    #expect(text.text.count == ScreenOCRTextProcessor.maximumCharacters)
    #expect(text.lineCount == 1)
  }

  @Test func joinsLinesWithSpacesAndMendsHyphenation() {
    #expect(ScreenOCRTextProcessor.joinLines("Hello\nworld\n!") == "Hello world !")
    #expect(ScreenOCRTextProcessor.joinLines("inter-\nnational trade") == "international trade")
    #expect(ScreenOCRTextProcessor.joinLines("well-\nKnown") == "well- Known")
    #expect(ScreenOCRTextProcessor.joinLines("- item\n- other") == "- item - other")
    #expect(ScreenOCRTextProcessor.joinLines("-\nlowercase") == "- lowercase")
    #expect(ScreenOCRTextProcessor.joinLines("single") == "single")
    #expect(ScreenOCRTextProcessor.joinLines("") == "")
  }

  @Test func resultOffersBothFormsAndACharacterCount() throws {
    let text = try #require(ScreenOCRTextProcessor.process(lines: ["one", "two"]))
    #expect(text.text == "one\ntwo")
    #expect(text.joinedText == "one two")
    #expect(text.characterCount == 7)
  }
}

struct ScreenOCRFailureTests {
  private struct Unrelated: Error, LocalizedError {
    var errorDescription: String? { "boom" }
  }

  @Test func userDeclinedCaptureMapsToPermissionDenied() {
    let failure = ScreenOCRFailure.fromCapture(
      domain: ScreenOCRFailure.captureErrorDomain, code: -3_801, description: "declined")
    #expect(failure == .permissionDenied)
  }

  @Test func otherCaptureErrorsKeepTheirDescription() {
    #expect(
      ScreenOCRFailure.fromCapture(
        domain: ScreenOCRFailure.captureErrorDomain, code: -3_802, description: "failed")
        == .captureFailed("failed"))
    #expect(
      ScreenOCRFailure.fromCapture(domain: "Other", code: -3_801, description: "x")
        == .captureFailed("x"))
  }

  @Test func mapsEveryErrorKind() {
    #expect(ScreenOCRFailure.map(CancellationError()) == nil)
    #expect(ScreenOCRFailure.map(ScreenOCRFailure.noDisplay) == .noDisplay)
    #expect(ScreenOCRFailure.map(OCRError.noTextFound) == .noTextFound)
    #expect(
      ScreenOCRFailure.map(OCRError.unreadableImage)
        == .recognitionFailed("Could not read image data."))
    #expect(ScreenOCRFailure.map(Unrelated()) == .recognitionFailed("boom"))
  }

  @Test func everyFailureHasAMessageThatNamesTheRemedy() {
    #expect(ScreenOCRFailure.permissionDenied.message.contains("System Settings"))
    #expect(ScreenOCRFailure.noTextFound.message.contains("No text"))
    #expect(ScreenOCRFailure.captureFailed("x").message.contains("x"))
    #expect(ScreenOCRFailure.recognitionFailed("y").message.contains("y"))
    #expect(!ScreenOCRFailure.noDisplay.message.isEmpty)
  }

  @Test func busyStatesAreTheOnesThatCanBeCancelled() {
    #expect(ScreenOCRState.requestingPermission.isBusy)
    #expect(ScreenOCRState.selecting.isBusy)
    #expect(ScreenOCRState.recognizing.isBusy)
    #expect(!ScreenOCRState.idle.isBusy)
    #expect(!ScreenOCRState.failed(.noTextFound).isBusy)
  }

  @Test func settingsLinkTargetsScreenRecording() {
    #expect(
      ScreenOCRServices.screenRecordingSettingsURL.absoluteString
        == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
  }
}
