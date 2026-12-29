import Foundation
import NotchTestSupport
import Synchronization

@testable import PluginClipboardOCR

/// Manually advanced clock that makes clipboard polling, TTL, and notice tests deterministic.
@MainActor
final class FakeClipboardClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now = Date(timeIntervalSinceReferenceDate: 0)
  private(set) var lastSleepDuration: TimeInterval?
  private(set) var recordedSleepDurations: [TimeInterval] = []
  private var sleepers: [UUID: Sleeper] = [:]

  var sleeperCount: Int { sleepers.count }

  var timeSource: ClipboardTimeSource {
    ClipboardTimeSource(
      now: { self.now },
      sleep: { try await self.sleep($0) }
    )
  }

  func advance(by interval: TimeInterval) async {
    await settle()
    now += interval
    for (id, sleeper) in sleepers where sleeper.deadline <= now {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await settle()
  }

  func setBack(by interval: TimeInterval) {
    now -= interval
  }

  func sleep(_ interval: TimeInterval) async throws {
    lastSleepDuration = interval
    recordedSleepDurations.append(interval)
    let id = UUID()
    let deadline = now + interval
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation {
        sleepers[id] = Sleeper(deadline: deadline, continuation: $0)
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
      }
    }
  }
}

/// Deterministic in-memory pasteboard fake that tracks metadata vs payload reads and races.
@MainActor
final class FakePasteboard: ClipboardPasteboard {
  private static let jpegMagic: [UInt8] = [0xFF, 0xD8, 0xFF]

  var changeCount: Int
  var nextMetadata: PasteboardMetadata
  var nextPayload: PasteboardPayload
  var readMetadataCount = 0
  var readPayloadCount = 0
  var writtenStrings: [String] = []
  var writtenImages: [Data] = []
  var onReadMetadata: (() -> Void)?
  var onReadPayload: (() -> Void)?

  init(changeCount: Int = 0) {
    self.changeCount = changeCount
    self.nextMetadata = PasteboardMetadata(changeCount: changeCount, types: [])
    self.nextPayload = .empty
  }

  func stage(
    types: Set<String> = ["public.utf8-plain-text"],
    source: String? = nil,
    frontmost: String? = nil,
    payload: PasteboardPayload
  ) {
    changeCount += 1
    nextMetadata = PasteboardMetadata(
      changeCount: changeCount,
      types: types,
      declaredSourceBundleID: source,
      frontmostAppBundleID: frontmost
    )
    nextPayload = payload
  }

  func readMetadata() -> PasteboardMetadata {
    readMetadataCount += 1
    let before = changeCount
    var metadata = nextMetadata
    onReadMetadata?()
    let after = changeCount
    metadata.changeCount = before == after ? after : -1
    return metadata
  }

  func readPayload(expectedChangeCount: Int) -> PasteboardPayload? {
    readPayloadCount += 1
    guard changeCount == expectedChangeCount else {
      return nil
    }
    let payload = nextPayload
    onReadPayload?()
    guard changeCount == expectedChangeCount else {
      return nil
    }
    return payload
  }

  @discardableResult
  func writeString(_ string: String) -> Int {
    writtenStrings.append(string)
    changeCount += 1
    nextMetadata = PasteboardMetadata(changeCount: changeCount, types: ["public.utf8-plain-text"])
    nextPayload = .text(string)
    return changeCount
  }

  @discardableResult
  func writeImageData(_ data: Data) -> Int {
    writtenImages.append(data)
    changeCount += 1
    let type = data.starts(with: Self.jpegMagic) ? "public.jpeg" : "public.png"
    nextMetadata = PasteboardMetadata(changeCount: changeCount, types: [type])
    nextPayload = .image(data)
    return changeCount
  }
}

/// Deterministic observer fake for app-activation and system sleep/wake notifications.
@MainActor
final class FakeEnvironmentObserver: ClipboardEnvironmentObserver {
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private(set) var isStarted = false

  private var onAppActivated: (@MainActor () -> Void)?
  private var onWillSleep: (@MainActor () -> Void)?
  private var onDidWake: (@MainActor () -> Void)?

  func start(
    onAppActivated: @escaping @MainActor () -> Void,
    onWillSleep: @escaping @MainActor () -> Void,
    onDidWake: @escaping @MainActor () -> Void
  ) {
    startCount += 1
    isStarted = true
    self.onAppActivated = onAppActivated
    self.onWillSleep = onWillSleep
    self.onDidWake = onDidWake
  }

  func stop() {
    stopCount += 1
    isStarted = false
    onAppActivated = nil
    onWillSleep = nil
    onDidWake = nil
  }

  func simulateAppActivated() {
    onAppActivated?()
  }

  func simulateWillSleep() {
    onWillSleep?()
  }

  func simulateDidWake() {
    onDidWake?()
  }
}

/// Thread-safe in-memory implementation of `ClipboardStorage` backed by `Synchronization.Mutex`.
final class InMemoryClipboardStorage: ClipboardStorage {
  struct SimulatedWriteError: Error {}

  private struct State: Sendable {
    var items: [ClipboardItem] = []
    var images: [UUID: Data] = [:]
    var saveItemsCallCount = 0
    var deleteAllCallCount = 0
    var deletedImageIDs: [UUID] = []
    var throwOnSaveImageData = false
  }

  private let state: Mutex<State>

  init(items: [ClipboardItem] = [], images: [UUID: Data] = [:]) {
    self.state = Mutex(State(items: items, images: images))
  }

  var snapshotItems: [ClipboardItem] {
    state.withLock { $0.items }
  }

  var snapshotImageIDs: Set<UUID> {
    state.withLock { Set($0.images.keys) }
  }

  var saveItemsCallCount: Int {
    state.withLock { $0.saveItemsCallCount }
  }

  var deleteAllCallCount: Int {
    state.withLock { $0.deleteAllCallCount }
  }

  var deletedImageIDs: [UUID] {
    state.withLock { $0.deletedImageIDs }
  }

  var throwOnSaveImageData: Bool {
    get { state.withLock { $0.throwOnSaveImageData } }
    set { state.withLock { $0.throwOnSaveImageData = newValue } }
  }

  func loadItems() -> [ClipboardItem] {
    state.withLock { $0.items }
  }

  func saveItems(_ items: [ClipboardItem]) throws {
    state.withLock {
      $0.items = items
      $0.saveItemsCallCount += 1
    }
  }

  func saveImageData(_ data: Data, for id: UUID) throws {
    try state.withLock {
      if $0.throwOnSaveImageData {
        throw SimulatedWriteError()
      }
      $0.images[id] = data
    }
  }

  func loadImageData(for id: UUID) -> Data? {
    state.withLock { $0.images[id] }
  }

  func deleteImageData(for id: UUID) {
    state.withLock {
      $0.images.removeValue(forKey: id)
      $0.deletedImageIDs.append(id)
    }
  }

  func deleteAll() {
    state.withLock {
      $0.items.removeAll()
      $0.images.removeAll()
      $0.deleteAllCallCount += 1
    }
  }
}

/// Deterministic `ImageProcessor` fake backed by `Synchronization.Mutex`.
final class FakeImageProcessor: ImageProcessor {
  private struct State: Sendable {
    var overrideResult: ProcessedImage??
    var callCount = 0
    var lastMaxThumbnailPixels: Int?
    var lastMaxInputBytes: Int?
    var lastMaxPixelCount: Int?
    var lastMaxStoredBytes: Int?
  }

  private let state = Mutex(State())

  var callCount: Int {
    state.withLock { $0.callCount }
  }

  func setOverrideResult(_ result: ProcessedImage??) {
    state.withLock { $0.overrideResult = result }
  }

  func processImageData(
    _ data: Data,
    maxThumbnailPixels: Int,
    maxInputBytes: Int,
    maxPixelCount: Int,
    maxStoredBytes: Int
  ) async -> ProcessedImage? {
    state.withLock {
      $0.callCount += 1
      $0.lastMaxThumbnailPixels = maxThumbnailPixels
      $0.lastMaxInputBytes = maxInputBytes
      $0.lastMaxPixelCount = maxPixelCount
      $0.lastMaxStoredBytes = maxStoredBytes
      if let overrideResult = $0.overrideResult {
        return overrideResult
      }
      guard
        !data.isEmpty,
        data.count <= maxInputBytes,
        data.count <= maxStoredBytes,
        maxThumbnailPixels > 0,
        maxPixelCount > 0,
        maxStoredBytes > 0
      else {
        return nil
      }
      let thumb = Data(data.prefix(min(data.count, 16)))
      return ProcessedImage(
        width: 320,
        height: 180,
        byteCount: data.count,
        thumbnailPNG: thumb,
        storedData: data
      )
    }
  }
}

/// Deterministic `TextRecognizer` fake supporting configurable results and suspension gates.
final class FakeTextRecognizer: TextRecognizer {
  private struct Waiter: Sendable {
    let id: UUID
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State: Sendable {
    var result: Result<OCRResult, any Error>
    var isSuspended = false
    var waiters: [Waiter] = []
    var callCount = 0
    var lastLanguages: [String]?
    var cancelledCount = 0
    var lastImageData: Data?
  }

  private let state: Mutex<State>

  init(
    result: Result<OCRResult, any Error> = .success(
      OCRResult(
        text: "Zażółć gęślą jaźń\nNotch Hub OCR",
        lineCount: 2,
        languages: ["pl-PL", "en-US"]
      )
    )
  ) {
    self.state = Mutex(State(result: result))
  }

  var callCount: Int {
    state.withLock { $0.callCount }
  }

  var lastLanguages: [String]? {
    state.withLock { $0.lastLanguages }
  }

  var cancelledCount: Int {
    state.withLock { $0.cancelledCount }
  }

  var lastImageData: Data? {
    state.withLock { $0.lastImageData }
  }

  var pendingWaiterCount: Int {
    state.withLock { $0.waiters.count }
  }

  func setResult(_ result: Result<OCRResult, any Error>) {
    state.withLock { $0.result = result }
  }

  func setSuspended(_ suspended: Bool) {
    let toResume = state.withLock { state -> [Waiter] in
      state.isSuspended = suspended
      guard !suspended else { return [] }
      let drained = state.waiters
      state.waiters.removeAll()
      return drained
    }
    for waiter in toResume {
      waiter.continuation.resume()
    }
  }

  func release() {
    setSuspended(false)
  }

  func recognizeText(in imageData: Data, languages: [String]) async throws -> OCRResult {
    let shouldSuspend = state.withLock { state -> Bool in
      state.callCount += 1
      state.lastLanguages = languages
      state.lastImageData = imageData
      return state.isSuspended
    }

    if shouldSuspend {
      try await waitForRelease()
    } else {
      try Task.checkCancellation()
    }

    let result = state.withLock { $0.result }
    return try result.get()
  }

  private func waitForRelease() async throws {
    let waiterID = UUID()
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { continuation in
        let resumeState = state.withLock { state -> Int in
          if !state.isSuspended {
            return 1
          }
          if Task.isCancelled {
            state.cancelledCount += 1
            return 2
          }
          state.waiters.append(Waiter(id: waiterID, continuation: continuation))
          return 0
        }
        switch resumeState {
        case 1:
          continuation.resume()
        case 2:
          continuation.resume(throwing: CancellationError())
        default:
          break
        }
      }
    } onCancel: {
      let removed = state.withLock { state -> Waiter? in
        guard let index = state.waiters.firstIndex(where: { $0.id == waiterID }) else {
          return nil
        }
        state.cancelledCount += 1
        return state.waiters.remove(at: index)
      }
      removed?.continuation.resume(throwing: CancellationError())
    }
  }
}

/// Fake workspace that records opened URLs and returns configured image picker results.
@MainActor
final class FakeClipboardWorkspace: ClipboardWorkspace {
  var openedURLs: [URL] = []
  var openResult = true
  var pickedFiles: [URL] = []
  var chooseCount = 0

  @discardableResult
  func openURL(_ url: URL) -> Bool {
    openedURLs.append(url)
    return openResult
  }

  func chooseImageFiles() async -> [URL] {
    chooseCount += 1
    return pickedFiles
  }
}

/// Groups fake dependencies injected into `ClipboardOCRPlugin` for assertions.
struct FakeClipboardEnvironment {
  let clock: FakeClipboardClock
  let pasteboard: FakePasteboard
  let observer: FakeEnvironmentObserver
  let storage: InMemoryClipboardStorage
  let imageProcessor: FakeImageProcessor
  let textRecognizer: FakeTextRecognizer
  let workspace: FakeClipboardWorkspace
  let screenOCR: ScreenOCRFakes
}

@MainActor
func makeFakeClipboardServices(
  clock: FakeClipboardClock = FakeClipboardClock(),
  pasteboard: FakePasteboard = FakePasteboard(),
  observer: FakeEnvironmentObserver = FakeEnvironmentObserver(),
  storage: InMemoryClipboardStorage = InMemoryClipboardStorage(),
  imageProcessor: FakeImageProcessor = FakeImageProcessor(),
  textRecognizer: FakeTextRecognizer = FakeTextRecognizer(),
  workspace: FakeClipboardWorkspace = FakeClipboardWorkspace(),
  screenOCR: ScreenOCRFakes = ScreenOCRFakes(),
  maxImageByteCount: Int = 16 * 1024 * 1024,
  maxThumbnailPixels: Int = 160,
  maxImagePixelCount: Int = 64_000_000,
  maxStoredImageByteCount: Int = 8 * 1024 * 1024
) -> (services: ClipboardServices, fakes: FakeClipboardEnvironment) {
  let services = ClipboardServices(
    pasteboard: pasteboard,
    environmentObserver: observer,
    storage: storage,
    imageProcessor: imageProcessor,
    textRecognizer: textRecognizer,
    workspace: workspace,
    screenOCR: screenOCR.services,
    time: clock.timeSource,
    maxImageByteCount: maxImageByteCount,
    maxThumbnailPixels: maxThumbnailPixels,
    maxImagePixelCount: maxImagePixelCount,
    maxStoredImageByteCount: maxStoredImageByteCount
  )
  let fakes = FakeClipboardEnvironment(
    clock: clock,
    pasteboard: pasteboard,
    observer: observer,
    storage: storage,
    imageProcessor: imageProcessor,
    textRecognizer: textRecognizer,
    workspace: workspace,
    screenOCR: screenOCR
  )
  return (services, fakes)
}
