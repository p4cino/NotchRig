import Foundation
import Synchronization

@testable import PluginClipboardOCR

/// Suspends callers until it is opened, and counts the ones cancelled while waiting.
final class ScreenOCRGate: Sendable {
  private struct Waiter {
    let id: UUID
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var isClosed = false
    var waiters: [Waiter] = []
    var cancelledCount = 0
  }

  private let state = Mutex(State())

  var waiterCount: Int { state.withLock { $0.waiters.count } }
  var cancelledCount: Int { state.withLock { $0.cancelledCount } }

  func close() {
    state.withLock { $0.isClosed = true }
  }

  func open() {
    let drained = state.withLock { state -> [Waiter] in
      state.isClosed = false
      let waiters = state.waiters
      state.waiters = []
      return waiters
    }
    for waiter in drained {
      waiter.continuation.resume()
    }
  }

  /// Returns at once while open. While closed it waits, and throws `CancellationError` if the task
  /// is cancelled, unless `ignoringCancellation` is set.
  func pass(ignoringCancellation: Bool = false) async throws {
    guard state.withLock({ $0.isClosed }) else { return }
    let id = UUID()
    if ignoringCancellation {
      try await withCheckedThrowingContinuation { continuation in
        let resumeNow = state.withLock { state -> Bool in
          guard state.isClosed else { return true }
          state.waiters.append(Waiter(id: id, continuation: continuation))
          return false
        }
        if resumeNow { continuation.resume() }
      }
      return
    }
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { continuation in
        let resumeNow = state.withLock { state -> Bool in
          guard state.isClosed else { return true }
          state.waiters.append(Waiter(id: id, continuation: continuation))
          return false
        }
        if resumeNow { continuation.resume() }
      }
    } onCancel: {
      let removed = state.withLock { state -> Waiter? in
        guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
        state.cancelledCount += 1
        return state.waiters.remove(at: index)
      }
      removed?.continuation.resume(throwing: CancellationError())
    }
  }
}

/// An image whose release can be asserted.
final class ScreenOCRFakeImage: ScreenOCRImage {
  let pixelWidth: Int
  let pixelHeight: Int
  private let released = Mutex(false)

  init(pixelWidth: Int, pixelHeight: Int) {
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
  }

  var isReleased: Bool { released.withLock { $0 } }

  func release() {
    released.withLock { $0 = true }
  }
}

@MainActor
final class ScreenOCRFakePermission: ScreenOCRPermission {
  var granted: Bool
  /// What the system prompt ends up allowing.
  var grantsOnRequest = false
  private(set) var requestCount = 0
  let gate = ScreenOCRGate()

  init(granted: Bool = true) {
    self.granted = granted
  }

  var isGranted: Bool { granted }

  func requestAccess() async -> Bool {
    requestCount += 1
    try? await gate.pass(ignoringCancellation: true)
    if grantsOnRequest { granted = true }
    return granted
  }
}

/// A selector the test finishes by hand, as the user finishes a drag.
@MainActor
final class ScreenOCRFakeSelector: ScreenOCRRegionSelector {
  private var continuation: CheckedContinuation<ScreenOCRSelection?, Never>?
  private(set) var hideFlags: [Bool] = []
  private(set) var dismissCount = 0

  var isShowing: Bool { continuation != nil }

  func selectRegion(hidesFromScreenCapture: Bool) async -> ScreenOCRSelection? {
    hideFlags.append(hidesFromScreenCapture)
    return await withCheckedContinuation { continuation = $0 }
  }

  func dismiss() {
    dismissCount += 1
    finish(nil)
  }

  /// The user finished the drag, or pressed Escape with `nil`.
  func complete(_ selection: ScreenOCRSelection?) {
    finish(selection)
  }

  private func finish(_ selection: ScreenOCRSelection?) {
    let pending = continuation
    continuation = nil
    pending?.resume(returning: selection)
  }
}

final class ScreenOCRFakeCapturer: ScreenOCRCapturer {
  private struct State {
    var selections: [ScreenOCRSelection] = []
    var images: [ScreenOCRFakeImage] = []
    var error: (any Error)?
    var ignoresCancellation = false
  }

  let gate = ScreenOCRGate()
  private let state = Mutex(State())

  var selections: [ScreenOCRSelection] { state.withLock { $0.selections } }
  var images: [ScreenOCRFakeImage] { state.withLock { $0.images } }

  func setError(_ error: (any Error)?) {
    state.withLock { $0.error = error }
  }

  func setIgnoresCancellation(_ value: Bool) {
    state.withLock { $0.ignoresCancellation = value }
  }

  func capture(_ selection: ScreenOCRSelection) async throws -> any ScreenOCRImage {
    let ignores = state.withLock { state -> Bool in
      state.selections.append(selection)
      return state.ignoresCancellation
    }
    try await gate.pass(ignoringCancellation: ignores)
    if let error = state.withLock({ $0.error }) {
      throw error
    }
    let image = ScreenOCRFakeImage(
      pixelWidth: selection.pixelWidth, pixelHeight: selection.pixelHeight)
    state.withLock { $0.images.append(image) }
    return image
  }
}

final class ScreenOCRFakeRecognizer: ScreenOCRRecognizer {
  private struct State {
    var result: Result<OCRResult, any Error> = .success(
      OCRResult(text: "Hello\nworld", lineCount: 2, languages: []))
    var languages: [[String]] = []
    var imageWasReleasedOnEntry: [Bool] = []
  }

  let gate = ScreenOCRGate()
  private let state = Mutex(State())

  var languages: [[String]] { state.withLock { $0.languages } }
  var imageWasReleasedOnEntry: [Bool] { state.withLock { $0.imageWasReleasedOnEntry } }

  func setResult(_ result: Result<OCRResult, any Error>) {
    state.withLock { $0.result = result }
  }

  func setText(_ text: String) {
    setResult(.success(OCRResult(text: text, lineCount: 1, languages: [])))
  }

  func recognizeText(in image: any ScreenOCRImage, languages: [String]) async throws -> OCRResult {
    let released = (image as? ScreenOCRFakeImage)?.isReleased ?? true
    state.withLock { state in
      state.languages.append(languages)
      state.imageWasReleasedOnEntry.append(released)
    }
    try await gate.pass()
    return try state.withLock { $0.result }.get()
  }
}

@MainActor
final class ScreenOCRFakeSystemSettings: ScreenOCRSystemSettings {
  private(set) var openCount = 0

  func openScreenRecordingSettings() -> Bool {
    openCount += 1
    return true
  }
}

/// Every fake behind "Recognize Text from Screen", ready to be injected.
@MainActor
final class ScreenOCRFakes {
  let permission: ScreenOCRFakePermission
  let selector = ScreenOCRFakeSelector()
  let capturer = ScreenOCRFakeCapturer()
  let recognizer = ScreenOCRFakeRecognizer()
  let systemSettings = ScreenOCRFakeSystemSettings()
  /// The host's "Hide from screen capture" setting.
  var hidesFromScreenCapture = false

  init(permissionGranted: Bool = true) {
    permission = ScreenOCRFakePermission(granted: permissionGranted)
  }

  var services: ScreenOCRServices {
    ScreenOCRServices(
      permission: permission,
      selector: selector,
      capturer: capturer,
      recognizer: recognizer,
      systemSettings: systemSettings,
      hidesFromScreenCapture: { [self] in hidesFromScreenCapture }
    )
  }
}

extension ScreenOCRSelection {
  /// A 200 × 80 pt selection on a Retina display.
  static let screenOCRSample = ScreenOCRSelection(
    displayID: 1,
    sourceRect: ScreenOCRRect(x: 100, y: 50, width: 200, height: 80),
    scale: 2,
    pixelWidth: 400,
    pixelHeight: 160
  )
}
