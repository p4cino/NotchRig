import Foundation
import NotchPluginSDK
import Observation

/// Coordinates clipboard polling, privacy filtering, local persistence and offline OCR jobs.
@Observable
@MainActor
final class ClipboardOCRModel {
  static let configurationKey = "configuration"
  static let activityKey = "ocr"
  static let activePollInterval: TimeInterval = 0.75
  static let idlePollInterval: TimeInterval = 2.0
  static let idleBackoffAfter: TimeInterval = 30.0
  static let noticeDuration: TimeInterval = 5.0
  static let supportedImageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "webp", "bmp", "gif",
  ]

  private(set) var items: [ClipboardItem] = []
  var filter: ClipboardFilter = .all
  var searchQuery: String = ""
  private(set) var isRunningOCR = false
  private(set) var notice: String?

  var configuration: ClipboardConfiguration {
    didSet {
      guard configuration != oldValue else { return }
      saveConfiguration()
      let removedIDs = store.enforceLimits(
        maxCount: configuration.maxHistoryCount,
        retentionHours: configuration.retentionHours,
        now: services.time.now()
      )
      if !removedIDs.isEmpty {
        deleteImageBlobs(removedIDs)
        syncItemsAndPersist()
      }
      if configuration.isCapturePaused != oldValue.isCapturePaused {
        if configuration.isCapturePaused {
          stopWatcher()
          cancelImageCapture()
        } else {
          lastSeenChangeCount = services.pasteboard.changeCount
          lastChangeAt = services.time.now()
          startWatcherIfNeeded()
        }
      }
      refreshCommands()
    }
  }

  var filteredItems: [ClipboardItem] {
    store.filtered(by: filter, query: searchQuery)
  }

  var hasLatestImage: Bool {
    items.contains { $0.isImage }
  }

  /// "Recognize Text from Screen": its own state machine, so this file stays about the clipboard.
  @ObservationIgnored let screenOCR: ScreenOCRModel

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: ClipboardServices
  @ObservationIgnored private var store: ClipboardHistoryStore
  @ObservationIgnored private var lastSeenChangeCount: Int
  @ObservationIgnored private var lastChangeAt: Date
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var isSleeping = false
  @ObservationIgnored private var watcherTask: Task<Void, Never>?
  @ObservationIgnored private var watcherTaskID: UUID?
  @ObservationIgnored private var imageCaptureTask: Task<Void, Never>?
  @ObservationIgnored private var imageCaptureTaskID: UUID?
  @ObservationIgnored private var ocrTask: Task<Void, Never>?
  @ObservationIgnored private var ocrTaskID: UUID?
  @ObservationIgnored private var pickerTask: Task<Void, Never>?
  @ObservationIgnored private var noticeTask: Task<Void, Never>?

  init(context: PluginContext, services: ClipboardServices) {
    self.context = context
    self.services = services
    let loadedConfig =
      context.preference(ClipboardConfiguration.self, forKey: Self.configurationKey)
      ?? ClipboardConfiguration()
    self.configuration = loadedConfig
    self.screenOCR = ScreenOCRModel(
      context: context, services: services.screenOCR, time: services.time)

    let now = services.time.now()
    var initialStore = ClipboardHistoryStore(items: services.storage.loadItems())
    let evicted = initialStore.enforceLimits(
      maxCount: loadedConfig.maxHistoryCount,
      retentionHours: loadedConfig.retentionHours,
      now: now
    )
    self.store = initialStore
    self.items = initialStore.items
    self.lastSeenChangeCount = services.pasteboard.changeCount
    self.lastChangeAt = now

    if !evicted.isEmpty {
      deleteImageBlobs(evicted)
      persistItems()
    }

    screenOCR.languagesProvider = { [weak self] in
      (self?.configuration.ocrLanguagePreset ?? .polishAndEnglish).languages
    }
    screenOCR.onChange = { [weak self] in
      self?.refreshCommands()
    }
    screenOCR.copyHandler = { [weak self] text in
      self?.copyScreenText(text)
    }

    services.environmentObserver.start(
      onAppActivated: { [weak self] in
        self?.checkPasteboardNow()
      },
      onWillSleep: { [weak self] in
        self?.handleWillSleep()
      },
      onDidWake: { [weak self] in
        self?.handleDidWake()
      }
    )

    startWatcherIfNeeded()
    refreshCommands()
  }

  // MARK: Lifecycle

  func stop() {
    isStopped = true
    services.environmentObserver.stop()
    stopWatcher()
    cancelImageCapture()
    cancelOCR()
    screenOCR.stop()
    pickerTask?.cancel()
    pickerTask = nil
    noticeTask?.cancel()
    noticeTask = nil
  }

  // MARK: Capture

  func checkPasteboardNow() {
    guard !isStopped else { return }
    let now = services.time.now()
    enforceRetentionIfNeeded(at: now)
    guard !configuration.isCapturePaused else { return }
    let currentCount = services.pasteboard.changeCount
    guard currentCount != lastSeenChangeCount else { return }

    let metadata = services.pasteboard.readMetadata()
    // Discard if the pasteboard changed while reading metadata; next check will re-read it.
    guard metadata.changeCount == currentCount else { return }

    let previousSeen = lastSeenChangeCount
    lastSeenChangeCount = currentCount
    lastChangeAt = now

    let privacyFilter = ClipboardPrivacyFilter(
      extraIgnoredBundleIDs: configuration.ignoredBundleIDs
    )
    if privacyFilter.shouldIgnore(metadata) {
      return
    }

    guard let payload = services.pasteboard.readPayload(expectedChangeCount: currentCount) else {
      lastSeenChangeCount = previousSeen
      return
    }
    let sourceApp = metadata.declaredSourceBundleID ?? metadata.frontmostAppBundleID
    handlePayload(
      payload,
      expectedChangeCount: currentCount,
      sourceAppBundleID: sourceApp,
      now: now
    )
  }

  // MARK: Item Actions

  func copyToPasteboard(_ item: ClipboardItem) {
    guard !isStopped else { return }
    let writtenCount: Int
    switch item.content {
    case .text(let string):
      writtenCount = services.pasteboard.writeString(string)
    case .link(let url):
      guard ClipboardItem.isSafeWebURL(url) else {
        showNotice(L10n.string("Blocked unsupported link."))
        return
      }
      writtenCount = services.pasteboard.writeString(url.absoluteString)
    case .image(let info):
      let data = services.storage.loadImageData(for: item.id) ?? info.thumbnailPNG
      writtenCount = services.pasteboard.writeImageData(data)
    }

    recordSelfWrite(changeCount: writtenCount)
    if store.promote(id: item.id, at: services.time.now()) {
      syncItemsAndPersist()
    }
  }

  func togglePin(_ item: ClipboardItem) {
    guard !isStopped else { return }
    if store.togglePin(id: item.id, now: services.time.now()) {
      syncItemsAndPersist()
    }
  }

  func delete(_ item: ClipboardItem) {
    guard !isStopped else { return }
    guard store.delete(id: item.id) else { return }
    services.storage.deleteImageData(for: item.id)
    syncItemsAndPersist()
    refreshCommands()
  }

  func clearHistory() {
    guard !isStopped else { return }
    cancelImageCapture()
    _ = store.clearAll()
    services.storage.deleteAll()
    items = []
    refreshCommands()
    showNotice(L10n.string("Clipboard history cleared."))
  }

  func openLink(_ url: URL) {
    guard !isStopped else { return }
    guard ClipboardItem.isSafeWebURL(url) else {
      showNotice(L10n.string("Blocked unsupported link."))
      return
    }
    _ = services.workspace.openURL(url)
  }

  func toggleCapturePaused() {
    guard !isStopped else { return }
    configuration.isCapturePaused.toggle()
  }

  func dismissNotice() {
    noticeTask?.cancel()
    noticeTask = nil
    notice = nil
  }

  // MARK: OCR

  func ocrItem(_ item: ClipboardItem) {
    guard !isStopped, case .image(let info) = item.content else { return }
    let storage = services.storage
    let itemID = item.id
    let fallback = info.thumbnailPNG
    startOCRTask(
      loadData: {
        await Self.loadStoredImageData(storage: storage, id: itemID, fallback: fallback)
      },
      sourceItemID: itemID
    )
  }

  func ocrLatestImage() {
    guard !isStopped else { return }
    guard let latest = items.first(where: { $0.isImage }) else {
      showNotice(L10n.string("No image in clipboard history."))
      return
    }
    ocrItem(latest)
  }

  func ocrImageFilePicker() {
    guard !isStopped else { return }
    pickerTask?.cancel()
    pickerTask = context.run { [weak self, workspace = services.workspace] in
      let urls = await workspace.chooseImageFiles()
      guard let self, !self.isStopped, !Task.isCancelled else { return }
      self.pickerTask = nil
      self.ocrDroppedFiles(urls)
    }
  }

  func ocrDroppedFiles(_ urls: [URL]) {
    guard !isStopped, let url = urls.first else { return }
    let ext = url.pathExtension.lowercased()
    guard Self.supportedImageExtensions.contains(ext) else {
      showNotice(L10n.string("Unsupported image file."))
      return
    }

    let maxBytes = services.maxImageByteCount
    startOCRTask(
      loadData: {
        try await Self.loadValidatedImageData(from: url, maxBytes: maxBytes)
      },
      sourceItemID: nil
    )
  }

  /// Puts recognised screen text on the clipboard. It runs only when the user presses Copy, and the
  /// write is recorded as our own so the history does not pick it up again.
  private func copyScreenText(_ text: String) {
    guard !isStopped else { return }
    let writtenCount = services.pasteboard.writeString(text)
    recordSelfWrite(changeCount: writtenCount)
    showNotice(L10n.string("Copied screen text."))
  }

  func cancelOCR() {
    ocrTaskID = nil
    ocrTask?.cancel()
    ocrTask = nil
    if isRunningOCR {
      isRunningOCR = false
      context.endActivity(key: Self.activityKey)
      refreshCommands()
    }
  }

  // MARK: Private Helpers

  private func enforceRetentionIfNeeded(at now: Date) {
    let removedIDs = store.enforceLimits(
      maxCount: configuration.maxHistoryCount,
      retentionHours: configuration.retentionHours,
      now: now
    )
    guard !removedIDs.isEmpty else { return }
    deleteImageBlobs(removedIDs)
    syncItemsAndPersist()
    refreshCommands()
  }

  private func cancelImageCapture() {
    imageCaptureTaskID = nil
    imageCaptureTask?.cancel()
    imageCaptureTask = nil
  }

  private func handlePayload(
    _ payload: PasteboardPayload,
    expectedChangeCount: Int,
    sourceAppBundleID: String?,
    now: Date
  ) {
    switch payload {
    case .empty:
      return

    case .text(let raw):
      guard let content = ClipboardItem.classifyText(raw) else { return }
      if case .text = content, raw.utf8.count > ClipboardItem.maxTextByteCount {
        showNotice(L10n.string("Clipped text was truncated to 128 KB."))
      }
      recordContent(content, rawImageData: nil, sourceAppBundleID: sourceAppBundleID, now: now)

    case .link(let url):
      guard ClipboardItem.isSafeWebURL(url) else { return }
      recordContent(.link(url), rawImageData: nil, sourceAppBundleID: sourceAppBundleID, now: now)

    case .image(let data):
      guard !data.isEmpty else { return }
      guard data.count <= services.maxImageByteCount else {
        showNotice(
          L10n.format(
            "Image exceeds the %lld MB size limit.", services.maxImageByteCount / (1024 * 1024)))
        return
      }
      imageCaptureTask?.cancel()
      let taskID = UUID()
      imageCaptureTaskID = taskID
      let processor = services.imageProcessor
      let maxThumbnailPixels = services.maxThumbnailPixels
      let maxInputBytes = services.maxImageByteCount
      let maxPixelCount = services.maxImagePixelCount
      let maxStoredBytes = services.maxStoredImageByteCount
      imageCaptureTask = context.run { [weak self] in
        let processed = await processor.processImageData(
          data,
          maxThumbnailPixels: maxThumbnailPixels,
          maxInputBytes: maxInputBytes,
          maxPixelCount: maxPixelCount,
          maxStoredBytes: maxStoredBytes
        )
        guard let self, self.imageCaptureTaskID == taskID, !self.isStopped, !Task.isCancelled
        else {
          return
        }
        self.imageCaptureTask = nil
        self.imageCaptureTaskID = nil
        guard self.services.pasteboard.changeCount == expectedChangeCount else {
          return
        }
        guard let processed else {
          self.showNotice(L10n.string("Could not process clipboard image."))
          return
        }
        let info = ClipboardImageInfo(
          width: processed.width,
          height: processed.height,
          byteCount: processed.byteCount,
          thumbnailPNG: processed.thumbnailPNG
        )
        self.recordContent(
          .image(info),
          rawImageData: processed.storedData,
          sourceAppBundleID: sourceAppBundleID,
          now: now
        )
      }
    }
  }

  private func recordContent(
    _ content: ClipboardContent,
    rawImageData: Data?,
    sourceAppBundleID: String?,
    now: Date
  ) {
    let previousStore = store
    let hash = ClipboardItem.hash(for: content, rawImageData: rawImageData)
    let newItem = ClipboardItem(
      content: content,
      contentHash: hash,
      capturedAt: now,
      sourceAppBundleID: sourceAppBundleID
    )
    let mutation = store.record(
      newItem,
      maxCount: configuration.maxHistoryCount,
      retentionHours: configuration.retentionHours,
      now: now
    )

    guard let active = mutation.activeItem else {
      store = previousStore
      showNotice(L10n.string("Clipboard history is full of pinned items."))
      return
    }

    if let rawImageData, active.id == newItem.id {
      do {
        try services.storage.saveImageData(rawImageData, for: active.id)
      } catch {
        store = previousStore
        showNotice(L10n.string("Could not save clipboard image."))
        return
      }
    }

    if !mutation.removedIDs.isEmpty {
      deleteImageBlobs(mutation.removedIDs)
    }

    if mutation.didChange {
      syncItemsAndPersist()
      refreshCommands()
    }
  }

  private func startOCRTask(
    loadData: @escaping @Sendable () async throws -> Data,
    sourceItemID: UUID?
  ) {
    ocrTask?.cancel()
    let taskID = UUID()
    ocrTaskID = taskID
    isRunningOCR = true
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("Vision OCR"),
        systemImage: "text.viewfinder",
        content: .text(L10n.string("Scanning…")),
        priority: .standard
      )
    )
    refreshCommands()

    let languages = configuration.ocrLanguagePreset.languages
    let recognizer = services.textRecognizer

    ocrTask = context.run { [weak self] in
      do {
        let data = try await loadData()
        guard !Task.isCancelled else { return }
        let result = try await recognizer.recognizeText(in: data, languages: languages)
        guard let self, self.ocrTaskID == taskID, !self.isStopped, !Task.isCancelled else {
          return
        }
        self.finishOCR(taskID: taskID, result: result, sourceItemID: sourceItemID)
      } catch is CancellationError {
        self?.finishOCRCancelled(taskID: taskID)
      } catch {
        guard let self, self.ocrTaskID == taskID, !self.isStopped, !Task.isCancelled else {
          return
        }
        self.finishOCRError(taskID: taskID, message: error.localizedDescription)
      }
    }
  }

  private func finishOCR(taskID: UUID, result: OCRResult, sourceItemID: UUID?) {
    guard ocrTaskID == taskID else { return }
    ocrTaskID = nil
    ocrTask = nil
    isRunningOCR = false
    context.endActivity(key: Self.activityKey)

    if let sourceItemID, store.setOCRText(result.text, for: sourceItemID) {
      syncItemsAndPersist()
    }

    let writtenCount = services.pasteboard.writeString(result.text)
    recordSelfWrite(changeCount: writtenCount)
    refreshCommands()

    let noticeText =
      result.lineCount == 1
      ? L10n.string("Copied OCR text (1 line).")
      : L10n.format("Copied OCR text (%lld lines).", result.lineCount)
    showNotice(noticeText)
  }

  private func finishOCRError(taskID: UUID, message: String) {
    guard ocrTaskID == taskID else { return }
    ocrTaskID = nil
    ocrTask = nil
    isRunningOCR = false
    context.endActivity(key: Self.activityKey)
    refreshCommands()
    showNotice(message)
  }

  private func finishOCRCancelled(taskID: UUID) {
    guard ocrTaskID == taskID else { return }
    ocrTaskID = nil
    ocrTask = nil
    isRunningOCR = false
    context.endActivity(key: Self.activityKey)
    refreshCommands()
  }

  private func startWatcherIfNeeded() {
    guard !isStopped, !isSleeping, !configuration.isCapturePaused, watcherTask == nil else {
      return
    }
    let sleep = services.time.sleep
    let taskID = UUID()
    watcherTaskID = taskID
    watcherTask = context.run { [weak self] in
      while !Task.isCancelled {
        guard let interval = self?.nextPollInterval() else {
          break
        }
        do {
          try await sleep(interval)
        } catch {
          break
        }
        guard !Task.isCancelled else { break }
        self?.checkPasteboardNow()
      }
      if self?.watcherTaskID == taskID {
        self?.watcherTask = nil
        self?.watcherTaskID = nil
      }
    }
  }

  private func nextPollInterval() -> TimeInterval? {
    guard !isStopped, !isSleeping, !configuration.isCapturePaused else { return nil }
    let elapsed = services.time.now().timeIntervalSince(lastChangeAt)
    return elapsed >= Self.idleBackoffAfter ? Self.idlePollInterval : Self.activePollInterval
  }

  private func stopWatcher() {
    watcherTaskID = nil
    watcherTask?.cancel()
    watcherTask = nil
  }

  private func handleWillSleep() {
    isSleeping = true
    stopWatcher()
  }

  private func handleDidWake() {
    isSleeping = false
    guard !isStopped, !configuration.isCapturePaused else { return }
    checkPasteboardNow()
    startWatcherIfNeeded()
  }

  private func recordSelfWrite(changeCount: Int) {
    lastSeenChangeCount = changeCount
    lastChangeAt = services.time.now()
  }

  private func syncItemsAndPersist() {
    items = store.items
    persistItems()
  }

  private func persistItems() {
    do {
      try services.storage.saveItems(store.items)
    } catch {
      showNotice(L10n.string("Could not save clipboard history."))
    }
  }

  private func deleteImageBlobs(_ ids: [UUID]) {
    for id in ids {
      services.storage.deleteImageData(for: id)
    }
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      return
    } catch {
      showNotice(L10n.string("Could not save clipboard settings."))
    }
  }

  private func showNotice(_ message: String) {
    notice = message
    noticeTask?.cancel()
    noticeTask = context.run { [weak self, sleep = services.time.sleep] in
      do {
        try await sleep(Self.noticeDuration)
      } catch {
        return
      }
      guard let self, !Task.isCancelled, self.notice == message else { return }
      self.notice = nil
      self.noticeTask = nil
    }
  }

  private func refreshCommands() {
    var commands: [PluginCommand] = [
      PluginCommand(
        key: "clipboard.clear",
        title: L10n.string("Clear Clipboard History"),
        keywords: ["clipboard", "clear", "delete", "history"],
        systemImage: "trash",
        perform: { [weak self] in
          self?.clearHistory()
        }
      ),
      PluginCommand(
        key: configuration.isCapturePaused ? "clipboard.resume" : "clipboard.pause",
        title:
          configuration.isCapturePaused
          ? L10n.string("Resume Clipboard Capture") : L10n.string("Pause Clipboard Capture"),
        keywords: ["clipboard", "pause", "resume", "privacy"],
        systemImage: configuration.isCapturePaused ? "play.circle" : "pause.circle",
        perform: { [weak self] in
          self?.toggleCapturePaused()
        }
      ),
      PluginCommand(
        key: "clipboard.ocr.file",
        title: L10n.string("Extract Text from Image…"),
        keywords: ["ocr", "scan", "text", "image", "file"],
        systemImage: "text.viewfinder",
        perform: { [weak self] in
          self?.ocrImageFilePicker()
        }
      ),
    ]

    if hasLatestImage {
      commands.append(
        PluginCommand(
          key: "clipboard.ocr.latest",
          title: L10n.string("Extract Text from Latest Image"),
          keywords: ["ocr", "clipboard", "image", "scan"],
          systemImage: "doc.text.viewfinder",
          perform: { [weak self] in
            self?.ocrLatestImage()
          }
        )
      )
    }

    commands.append(contentsOf: screenOCR.commands())

    if isRunningOCR {
      commands.append(
        PluginCommand(
          key: "clipboard.ocr.cancel",
          title: L10n.string("Cancel OCR"),
          keywords: ["ocr", "cancel", "stop"],
          systemImage: "xmark.circle",
          perform: { [weak self] in
            self?.cancelOCR()
          }
        )
      )
    }

    context.setCommands(commands)
  }

  private nonisolated static func loadStoredImageData(
    storage: any ClipboardStorage,
    id: UUID,
    fallback: Data
  ) async -> Data {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let data = storage.loadImageData(for: id) ?? fallback
        continuation.resume(returning: data)
      }
    }
  }

  private nonisolated static func loadValidatedImageData(
    from url: URL,
    maxBytes: Int
  ) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let fileManager = FileManager.default
          if let attributes = try? fileManager.attributesOfItem(atPath: url.path),
            (attributes[.type] as? FileAttributeType) == .typeSymbolicLink
          {
            throw OCRError.unreadableImage
          }

          let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
          guard values.isRegularFile == true else {
            throw OCRError.unreadableImage
          }
          if let fileSize = values.fileSize, fileSize > maxBytes {
            throw OCRError.imageTooLarge(maxBytes: maxBytes)
          }

          let data = try Data(contentsOf: url)
          guard !data.isEmpty else {
            throw OCRError.emptyImageData
          }
          guard data.count <= maxBytes else {
            throw OCRError.imageTooLarge(maxBytes: maxBytes)
          }
          continuation.resume(returning: data)
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }
}
