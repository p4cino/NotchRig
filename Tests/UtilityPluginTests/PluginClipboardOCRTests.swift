import Foundation
import NotchCore
import NotchPluginSDK
import NotchSHA256
import NotchTestSupport
import Testing

@testable import PluginClipboardOCR

#if os(macOS)
  import AppKit
  import ImageIO
  import UniformTypeIdentifiers
#endif

@MainActor
struct PluginClipboardOCRTests {
  private let store = InMemoryStore()
  private let hub: NotchRig
  private let id = ClipboardOCRPlugin.manifest.id

  init() {
    hub = NotchRig(store: store)
  }

  private func register(
    clock: FakeClipboardClock = FakeClipboardClock(),
    storage: InMemoryClipboardStorage = InMemoryClipboardStorage(),
    maxImageByteCount: Int = 16 * 1024 * 1024
  ) throws -> FakeClipboardEnvironment {
    let (services, fakes) = makeFakeClipboardServices(
      clock: clock,
      storage: storage,
      maxImageByteCount: maxImageByteCount
    )
    try hub.plugins.register(ClipboardOCRPlugin.self) {
      ClipboardOCRPlugin(services: services)
    }
    return fakes
  }

  private func activeModel() throws -> ClipboardOCRModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? ClipboardOCRPlugin)
    return try #require(plugin.model)
  }

  private var commandKeys: Set<String> {
    Set(hub.commands.search("").map(\.id.key))
  }

  // MARK: Manifest & Lifecycle

  @Test func manifestMatchesProductivitySpec() throws {
    let manifest = ClipboardOCRPlugin.manifest
    #expect(manifest.isEnabledByDefault)
    #expect(manifest.permissions == [.screenRecording])
    #expect(manifest.shortName == "Clipboard")
    #expect(manifest.category == .productivity)
  }

  @Test func startingDoesNotReadPasteboard() async throws {
    let fakes = try register()
    await settle()

    #expect(fakes.observer.startCount == 1)
    #expect(fakes.observer.isStarted)
    #expect(fakes.pasteboard.readMetadataCount == 0)
    #expect(fakes.pasteboard.readPayloadCount == 0)
    #expect(fakes.clock.sleeperCount == 1)
    #expect(
      commandKeys == [
        "clipboard.clear", "clipboard.pause", "clipboard.ocr.file", "clipboard.ocr.screen",
      ])
  }

  @Test func disablingStopsSynchronouslyReleasesModelAndCancelsOCR() async throws {
    let fakes = try register()
    fakes.pasteboard.stage(payload: .image(Data("png-bytes".utf8)))
    try activeModel().checkPasteboardNow()
    await settle()
    let imageItem = try #require(try activeModel().items.first)

    fakes.textRecognizer.setSuspended(true)
    weak var weakModel: ClipboardOCRModel?
    try {
      let model = try activeModel()
      weakModel = model
      model.ocrItem(imageItem)
    }()

    try await wait { fakes.textRecognizer.pendingWaiterCount == 1 }
    #expect(!hub.activities.ranked.isEmpty)

    hub.plugins.setEnabled(false, for: id)
    #expect(fakes.observer.stopCount == 1)
    #expect(!fakes.observer.isStarted)
    #expect(weakModel == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandKeys.isEmpty)

    await settle()
    #expect(fakes.clock.sleeperCount == 0)
    #expect(fakes.textRecognizer.cancelledCount == 1)
    #expect(fakes.pasteboard.writtenStrings.isEmpty)

    let metadataReadsBefore = fakes.pasteboard.readMetadataCount
    let payloadReadsBefore = fakes.pasteboard.readPayloadCount
    fakes.pasteboard.stage(payload: .text("after disable"))
    await fakes.clock.advance(by: 60)
    #expect(fakes.pasteboard.readMetadataCount == metadataReadsBefore)
    #expect(fakes.pasteboard.readPayloadCount == payloadReadsBefore)
  }

  @Test func reEnablingLoadsPersistedItemsCleanly() async throws {
    let sharedStorage = InMemoryClipboardStorage()
    let fakes = try register(storage: sharedStorage)
    fakes.pasteboard.stage(payload: .text("persisted snippet"))
    try activeModel().checkPasteboardNow()
    #expect(sharedStorage.snapshotItems.count == 1)

    hub.plugins.setEnabled(false, for: id)
    await settle()
    hub.plugins.setEnabled(true, for: id)
    await settle()

    let restored = try activeModel()
    #expect(restored.items.count == 1)
    #expect(restored.items.first?.previewText == "persisted snippet")
    #expect(fakes.observer.startCount == 2)
  }

  // MARK: SHA-256 Known-Answer Vectors

  @Test(arguments: [
    ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
    ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
    (
      String(repeating: "a", count: 55),
      "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"
    ),
    (
      String(repeating: "a", count: 56),
      "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"
    ),
    (
      String(repeating: "a", count: 64),
      "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"
    ),
    (
      String(repeating: "a", count: 128),
      "6836cf13bac400e9105071cd6af47084dfacad4e5e302c94bfed24e013afb73e"
    ),
  ])
  func sha256MatchesKnownAnswerVectors(input: String, expected: String) {
    #expect(NotchSHA256.hexDigest(input) == expected)
  }

  // MARK: Privacy Filtering

  @Test(arguments: [
    "org.nspasteboard.ConcealedType",
    "org.nspasteboard.TransientType",
    "org.nspasteboard.AutoGeneratedType",
    "com.nspasteboard.ConcealedType",
    "de.petermaurer.TransientPasteboardType",
    "com.agilebits.onepassword",
    "org.keepassxc.concealed",
    "com.example.custom.concealed",
    "com.example.TransientThing",
  ])
  func ignoresConcealedAndTransientPasteboardTypes(type: String) throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(types: ["public.utf8-plain-text", type], payload: .text("s3cr3t"))
    model.checkPasteboardNow()

    #expect(fakes.pasteboard.readMetadataCount == 1)
    #expect(fakes.pasteboard.readPayloadCount == 0)
    #expect(model.items.isEmpty)
    #expect(fakes.storage.snapshotItems.isEmpty)
  }

  @Test func ignoresConcealedImageWithoutReadingPayload() async throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(
      types: ["public.png", "org.nspasteboard.ConcealedType"],
      payload: .image(Data("secret-qr".utf8))
    )
    model.checkPasteboardNow()
    await settle()

    #expect(fakes.pasteboard.readMetadataCount == 1)
    #expect(fakes.pasteboard.readPayloadCount == 0)
    #expect(fakes.imageProcessor.callCount == 0)
    #expect(model.items.isEmpty)
    #expect(fakes.storage.snapshotItems.isEmpty)
  }

  @Test(arguments: [
    "com.apple.passwords",
    "com.apple.Passwords.MenuBarExtra",
    "com.apple.keychainaccess",
    "com.1password.1password",
    "com.bitwarden.desktop",
    "org.keepassxc.keepassxc",
    "com.1password.safari-extension",
  ])
  func ignoresExcludedPasswordManagerBundles(bundleID: String) throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(source: bundleID, payload: .text("password-from-source"))
    model.checkPasteboardNow()
    fakes.pasteboard.stage(frontmost: bundleID, payload: .text("password-from-frontmost"))
    model.checkPasteboardNow()

    #expect(fakes.pasteboard.readMetadataCount == 2)
    #expect(fakes.pasteboard.readPayloadCount == 0)
    #expect(model.items.isEmpty)
    #expect(fakes.storage.snapshotItems.isEmpty)
  }

  @Test func ignoresCustomConfiguredBundleIDs() throws {
    let fakes = try register()
    let model = try activeModel()
    model.configuration.ignoredBundleIDs = ["  Com.Example.Vault  "]

    fakes.pasteboard.stage(source: "com.example.vault", payload: .text("custom-secret"))
    model.checkPasteboardNow()

    #expect(fakes.pasteboard.readPayloadCount == 0)
    #expect(model.items.isEmpty)
    #expect(fakes.storage.snapshotItems.isEmpty)
  }

  // MARK: M1 Pasteboard Race Conditions

  @Test func discardsPayloadWhenChangeCountMovesDuringReadPayload() throws {
    let fakes = try register()
    let model = try activeModel()
    var didRace = false
    fakes.pasteboard.onReadPayload = {
      guard !didRace else { return }
      didRace = true
      fakes.pasteboard.stage(payload: .text("newer-entry"))
    }

    fakes.pasteboard.stage(payload: .text("stale-entry"))
    model.checkPasteboardNow()
    #expect(model.items.isEmpty)

    // Restored lastSeenChangeCount ensures the next tick captures the new entry cleanly.
    model.checkPasteboardNow()
    #expect(model.items.map(\.previewText) == ["newer-entry"])
  }

  @Test func discardsReadWhenChangeCountMovesDuringReadMetadata() throws {
    let fakes = try register()
    let model = try activeModel()
    var didRace = false
    fakes.pasteboard.onReadMetadata = {
      guard !didRace else { return }
      didRace = true
      fakes.pasteboard.stage(payload: .text("after-metadata-race"))
    }

    fakes.pasteboard.stage(payload: .text("before-metadata-race"))
    model.checkPasteboardNow()
    #expect(fakes.pasteboard.readPayloadCount == 0)
    #expect(model.items.isEmpty)

    model.checkPasteboardNow()
    #expect(model.items.map(\.previewText) == ["after-metadata-race"])
  }

  // MARK: Deduplication, Self-Write Suppression, Classification & Safe URLs

  @Test func textDeduplicationPromotesAndPreservesIDAndPin() async throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(payload: .text("alpha"))
    model.checkPasteboardNow()
    let original = try #require(model.items.first)
    model.togglePin(original)

    await fakes.clock.advance(by: 5)
    fakes.pasteboard.stage(payload: .text("beta"))
    model.checkPasteboardNow()

    await fakes.clock.advance(by: 5)
    fakes.pasteboard.stage(payload: .text("alpha"))
    model.checkPasteboardNow()

    #expect(model.items.count == 2)
    #expect(model.items[0].id == original.id)
    #expect(model.items[0].isPinned)
    #expect(model.items[0].capturedAt == fakes.clock.now)
  }

  @Test func imageDeduplicationPreservesIDPinAndOCRText() async throws {
    let fakes = try register()
    let model = try activeModel()
    let pngData = Data("image-one".utf8)

    fakes.pasteboard.stage(payload: .image(pngData))
    model.checkPasteboardNow()
    await settle()
    let original = try #require(model.items.first)
    model.togglePin(original)

    fakes.textRecognizer.setResult(
      .success(OCRResult(text: "Invoice #42", lineCount: 1, languages: ["pl-PL", "en-US"]))
    )
    model.ocrItem(original)
    try await wait { fakes.textRecognizer.callCount == 1 }
    await settle()

    await fakes.clock.advance(by: 5)
    fakes.pasteboard.stage(payload: .text("spacer"))
    model.checkPasteboardNow()

    await fakes.clock.advance(by: 5)
    fakes.pasteboard.stage(payload: .image(pngData))
    model.checkPasteboardNow()
    await settle()

    #expect(model.items.count == 2)
    #expect(model.items[0].id == original.id)
    #expect(model.items[0].isPinned)
    guard case .image(let info) = model.items[0].content else {
      Issue.record("Expected image content")
      return
    }
    #expect(info.ocrText == "Invoice #42")
  }

  @Test func copyToPasteboardSuppressesSelfRecapture() async throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(payload: .text("first"))
    model.checkPasteboardNow()
    fakes.pasteboard.stage(payload: .text("second"))
    model.checkPasteboardNow()
    let first = try #require(model.items.last)
    let payloadReadsBeforeCopy = fakes.pasteboard.readPayloadCount

    model.copyToPasteboard(first)
    await fakes.clock.advance(by: ClipboardOCRModel.activePollInterval)

    #expect(fakes.pasteboard.writtenStrings == ["first"])
    #expect(fakes.pasteboard.readPayloadCount == payloadReadsBeforeCopy)
    #expect(model.items.count == 2)
    #expect(model.items[0].id == first.id)
  }

  @Test func ignoresWhitespaceOnlyText() throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(payload: .text("   \n\t  "))
    model.checkPasteboardNow()

    #expect(model.items.isEmpty)
    #expect(fakes.storage.snapshotItems.isEmpty)
  }

  @Test func classifiesOnlySingleLineWebURLsAndBlocksUnsafeOpen() throws {
    let fakes = try register()
    let model = try activeModel()

    #expect(
      ClipboardItem.classifyText("http://example.com")
        == .link(URL(string: "http://example.com")!)
    )
    #expect(
      ClipboardItem.classifyText("https://notchrig.dev/docs")
        == .link(URL(string: "https://notchrig.dev/docs")!)
    )
    #expect(ClipboardItem.classifyText("javascript:alert(1)") == .text("javascript:alert(1)"))
    #expect(ClipboardItem.classifyText("file:///etc/passwd") == .text("file:///etc/passwd"))
    let multiline = "https://example.com\nhttps://example.org"
    #expect(ClipboardItem.classifyText(multiline) == .text(multiline))

    let unsafeURL = try #require(URL(string: "javascript:alert(1)"))
    model.openLink(unsafeURL)
    #expect(fakes.workspace.openedURLs.isEmpty)
    #expect(model.notice == "Blocked unsupported link.")

    let fileURL = try #require(URL(string: "file:///etc/passwd"))
    model.openLink(fileURL)
    #expect(fakes.workspace.openedURLs.isEmpty)

    let safeURL = try #require(URL(string: "https://example.com"))
    model.openLink(safeURL)
    #expect(fakes.workspace.openedURLs == [safeURL])
  }

  @Test func truncatesUTF8CleanlyAndNotifiesForOversizedText() throws {
    let polish = "zażółć"
    guard case .text(let truncated5) = ClipboardItem.classifyText(polish, maxBytes: 5) else {
      Issue.record("Expected text content")
      return
    }
    #expect(truncated5 == "zaż")
    #expect(truncated5.utf8.count <= 5)

    guard case .text(let truncated4) = ClipboardItem.classifyText(polish, maxBytes: 4) else {
      Issue.record("Expected text content")
      return
    }
    #expect(truncated4 == "zaż")
    #expect(truncated4.utf8.count == 4)

    guard case .text(let empty) = ClipboardItem.classifyText("ż", maxBytes: 1) else {
      Issue.record("Expected text content")
      return
    }
    #expect(empty.isEmpty)

    let fakes = try register()
    let model = try activeModel()
    let oversized = String(repeating: "ż", count: 70_000)
    fakes.pasteboard.stage(payload: .text(oversized))
    model.checkPasteboardNow()

    #expect(model.notice == "Clipped text was truncated to 128 KB.")
    guard case .text(let stored) = model.items.first?.content else {
      Issue.record("Expected stored text item")
      return
    }
    #expect(stored.utf8.count == ClipboardItem.maxTextByteCount)
  }

  // MARK: Retention, TTL, Pin Limits, Rollback & Configuration

  @Test func evictsOldestUnpinnedAndDeletesImageBlobsWhileKeepingPinned() async throws {
    let fakes = try register()
    let model = try activeModel()
    model.configuration.maxHistoryCount = 10

    fakes.pasteboard.stage(payload: .image(Data("pinned-img".utf8)))
    model.checkPasteboardNow()
    await settle()
    let pinned = try #require(model.items.first)
    model.togglePin(pinned)

    fakes.pasteboard.stage(payload: .image(Data("evicted-img".utf8)))
    model.checkPasteboardNow()
    await settle()
    let evicted = try #require(model.items.first)

    for index in 0..<9 {
      fakes.pasteboard.stage(payload: .text("item-\(index)"))
      model.checkPasteboardNow()
    }

    #expect(model.items.count == 10)
    #expect(model.items.contains { $0.id == pinned.id })
    #expect(!model.items.contains { $0.id == evicted.id })
    #expect(fakes.storage.deletedImageIDs.contains(evicted.id))
    #expect(!fakes.storage.snapshotImageIDs.contains(evicted.id))
    #expect(fakes.storage.snapshotImageIDs.contains(pinned.id))
  }

  @Test func saveImageDataFailureRollsBackWithoutEvictingExistingItems() async throws {
    let fakes = try register()
    let model = try activeModel()
    model.configuration.maxHistoryCount = 10

    for index in 0..<10 {
      fakes.pasteboard.stage(payload: .text("existing-\(index)"))
      model.checkPasteboardNow()
    }
    let beforeItems = model.items
    fakes.storage.throwOnSaveImageData = true

    fakes.pasteboard.stage(payload: .image(Data("failing-img".utf8)))
    model.checkPasteboardNow()
    await settle()

    #expect(model.items == beforeItems)
    #expect(model.notice == "Could not save clipboard image.")
  }

  @Test func pinnedFullLimitAndUnpinRefreshesTimestamp() async throws {
    let fakes = try register()
    let model = try activeModel()
    model.configuration.maxHistoryCount = 10
    model.configuration.retentionHours = 1

    for index in 0..<10 {
      fakes.pasteboard.stage(payload: .text("pinned-\(index)"))
      model.checkPasteboardNow()
      let item = try #require(model.items.first)
      model.togglePin(item)
    }

    fakes.pasteboard.stage(payload: .text("overflow"))
    model.checkPasteboardNow()
    #expect(model.items.count == 10)
    #expect(!model.items.contains { $0.previewText == "overflow" })
    #expect(model.notice == "Clipboard history is full of pinned items.")

    // Advance past retentionHours, unpin one item, and verify its timestamp refreshes.
    await fakes.clock.advance(by: 2 * 3600)
    let unpinned = try #require(model.items.last)
    model.togglePin(unpinned)
    let refreshed = try #require(model.items.first { $0.id == unpinned.id })
    #expect(refreshed.capturedAt == fakes.clock.now)

    fakes.pasteboard.stage(payload: .text("replacement"))
    model.checkPasteboardNow()
    #expect(model.items.count == 10)
    #expect(model.items.contains { $0.previewText == "replacement" })

    // Running TTL immediately must not expire a second freshly unpinned entry.
    let second = try #require(model.items.first { $0.isPinned })
    model.togglePin(second)
    await fakes.clock.advance(by: ClipboardOCRModel.idlePollInterval)
    #expect(model.items.contains { $0.id == second.id })
  }

  @Test func idleTTLExpiresUnpinnedWithoutPasteboardChange() async throws {
    let fakes = try register()
    let model = try activeModel()
    model.configuration.retentionHours = 1

    fakes.pasteboard.stage(payload: .image(Data("expiring-img".utf8)))
    model.checkPasteboardNow()
    await settle()
    let expiring = try #require(model.items.first)

    fakes.pasteboard.stage(payload: .text("keep-me"))
    model.checkPasteboardNow()
    let pinned = try #require(model.items.first)
    model.togglePin(pinned)

    // Advance past retention without changing pasteboard.changeCount.
    await fakes.clock.advance(by: 2 * 3600)

    #expect(model.items.map(\.id) == [pinned.id])
    #expect(fakes.storage.deletedImageIDs.contains(expiring.id))
  }

  @Test func shrinkingMaxHistoryCountEvictsExcessImmediately() async throws {
    let fakes = try register()
    let model = try activeModel()
    model.configuration.maxHistoryCount = 12

    fakes.pasteboard.stage(payload: .image(Data("oldest-img".utf8)))
    model.checkPasteboardNow()
    await settle()
    let oldestImage = try #require(model.items.first)

    for index in 0..<11 {
      fakes.pasteboard.stage(payload: .text("entry-\(index)"))
      model.checkPasteboardNow()
    }
    #expect(model.items.count == 12)

    model.configuration.maxHistoryCount = 10
    #expect(model.items.count == 10)
    #expect(!model.items.contains { $0.id == oldestImage.id })
    #expect(fakes.storage.deletedImageIDs.contains(oldestImage.id))
  }

  @Test func retentionHoursExpiresOldUnpinnedAndZeroKeepsForever() async throws {
    let fakes = try register()
    let model = try activeModel()
    model.configuration.retentionHours = 1

    fakes.pasteboard.stage(payload: .text("pinned-old"))
    model.checkPasteboardNow()
    let pinned = try #require(model.items.first)
    model.togglePin(pinned)

    fakes.pasteboard.stage(payload: .text("unpinned-old"))
    model.checkPasteboardNow()

    await fakes.clock.advance(by: 2 * 3600)
    fakes.pasteboard.stage(payload: .text("fresh"))
    model.checkPasteboardNow()

    #expect(model.items.map(\.previewText) == ["fresh", "pinned-old"])

    model.configuration.retentionHours = 0
    await fakes.clock.advance(by: 30 * 24 * 3600)
    fakes.pasteboard.stage(payload: .text("much-later"))
    model.checkPasteboardNow()

    #expect(model.items.count == 3)
  }

  @Test func clearHistoryWipesMemoryStorageAndCommands() async throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(payload: .image(Data("img".utf8)))
    model.checkPasteboardNow()
    await settle()
    #expect(commandKeys.contains("clipboard.ocr.latest"))

    model.clearHistory()
    #expect(model.items.isEmpty)
    #expect(fakes.storage.snapshotItems.isEmpty)
    #expect(fakes.storage.snapshotImageIDs.isEmpty)
    #expect(fakes.storage.deleteAllCallCount == 1)
    #expect(!commandKeys.contains("clipboard.ocr.latest"))
    #expect(model.notice == "Clipboard history cleared.")
  }

  @Test func configurationClampsAndFallsBackPerFieldAndSkipsUnchangedPersist() throws {
    let key = "plugin.\(id).\(ClipboardOCRModel.configurationKey)"
    let customStore = InMemoryStore()
    let json =
      #"{"maxHistoryCount": 999, "retentionHours": -5, "#
      + #""isCapturePaused": "oops", "ocrLanguagePreset": "unknown", "#
      + #""ignoredBundleIDs": ["com.a"]}"#
    customStore.setData(Data(json.utf8), forKey: key)

    let customHub = NotchRig(store: customStore)
    let (services, _) = makeFakeClipboardServices()
    try customHub.plugins.register(ClipboardOCRPlugin.self) {
      ClipboardOCRPlugin(services: services)
    }
    let plugin = try #require(customHub.plugins.activePlugin(id) as? ClipboardOCRPlugin)
    let model = try #require(plugin.model)

    #expect(model.configuration.maxHistoryCount == 200)
    #expect(model.configuration.retentionHours == 0)
    #expect(!model.configuration.isCapturePaused)
    #expect(model.configuration.ocrLanguagePreset == .polishAndEnglish)
    #expect(model.configuration.ignoredBundleIDs == ["com.a"])

    let cleanStore = InMemoryStore()
    let cleanHub = NotchRig(store: cleanStore)
    let (cleanServices, _) = makeFakeClipboardServices()
    try cleanHub.plugins.register(ClipboardOCRPlugin.self) {
      ClipboardOCRPlugin(services: cleanServices)
    }
    let cleanPlugin = try #require(cleanHub.plugins.activePlugin(id) as? ClipboardOCRPlugin)
    let cleanModel = try #require(cleanPlugin.model)
    cleanModel.configuration = ClipboardConfiguration()
    #expect(cleanStore.storage.isEmpty)
  }

  // MARK: Search & Filter Pills

  @Test func searchIsCaseAndPolishDiacriticInsensitiveAndRespectsFilters() async throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(payload: .text("Zażółć gęślą jaźń"))
    model.checkPasteboardNow()
    let textItem = try #require(model.items.first)
    model.togglePin(textItem)

    fakes.pasteboard.stage(payload: .text("https://notchrig.dev/polish"))
    model.checkPasteboardNow()

    fakes.pasteboard.stage(payload: .image(Data("receipt".utf8)))
    model.checkPasteboardNow()
    await settle()
    let imageItem = try #require(model.items.first)
    fakes.textRecognizer.setResult(
      .success(OCRResult(text: "Paragon Żabka", lineCount: 1, languages: ["pl-PL", "en-US"]))
    )
    model.ocrItem(imageItem)
    try await wait { fakes.textRecognizer.callCount == 1 }
    await settle()

    model.searchQuery = "zazolc"
    #expect(model.filteredItems.map(\.id) == [textItem.id])

    model.searchQuery = "zabka"
    #expect(model.filteredItems.map(\.id) == [imageItem.id])

    model.searchQuery = "notchrig.dev"
    #expect(model.filteredItems.count == 1)
    #expect(model.filteredItems.first?.isLink == true)

    model.searchQuery = ""
    model.filter = .all
    #expect(model.filteredItems.count == 3)
    model.filter = .text
    #expect(model.filteredItems.count == 1)
    model.filter = .links
    #expect(model.filteredItems.count == 1)
    model.filter = .images
    #expect(model.filteredItems.count == 1)
    model.filter = .pinned
    #expect(model.filteredItems.map(\.id) == [textItem.id])
  }

  // MARK: Adaptive Polling, Sleep/Wake, App Activation & Pause/Resume

  @Test func adaptivePollingBacksOffAfterIdleAndResetsOnChange() async throws {
    let fakes = try register()
    await settle()

    #expect(fakes.clock.lastSleepDuration == ClipboardOCRModel.activePollInterval)

    for _ in 0..<40 {
      await fakes.clock.advance(by: ClipboardOCRModel.activePollInterval)
    }
    #expect(fakes.clock.lastSleepDuration == ClipboardOCRModel.idlePollInterval)

    fakes.pasteboard.stage(payload: .text("wake up polling"))
    await fakes.clock.advance(by: ClipboardOCRModel.idlePollInterval)

    #expect(try activeModel().items.count == 1)
    #expect(fakes.clock.lastSleepDuration == ClipboardOCRModel.activePollInterval)
  }

  @Test func sleepStopsPollingAndWakeChecksImmediately() async throws {
    let fakes = try register()
    await settle()
    #expect(fakes.clock.sleeperCount == 1)

    fakes.observer.simulateWillSleep()
    await settle()
    #expect(fakes.clock.sleeperCount == 0)

    let readsBeforeSleep = fakes.pasteboard.readMetadataCount
    fakes.pasteboard.stage(payload: .text("copied before wake"))
    await fakes.clock.advance(by: 60)
    #expect(fakes.pasteboard.readMetadataCount == readsBeforeSleep)

    fakes.observer.simulateDidWake()
    await settle()
    #expect(try activeModel().items.first?.previewText == "copied before wake")
    #expect(fakes.clock.sleeperCount == 1)
  }

  @Test func rapidPauseResumeLeavesSingleWatcher() async throws {
    let fakes = try register()
    let model = try activeModel()
    await settle()

    model.toggleCapturePaused()
    model.toggleCapturePaused()
    await settle()
    #expect(fakes.clock.sleeperCount == 1)

    let readsBefore = fakes.pasteboard.readMetadataCount
    fakes.pasteboard.stage(payload: .text("single-poll"))
    await fakes.clock.advance(by: ClipboardOCRModel.activePollInterval)
    #expect(fakes.pasteboard.readMetadataCount == readsBefore + 1)
    #expect(model.items.map(\.previewText) == ["single-poll"])
  }

  @Test func appActivationTriggersImmediateCheck() async throws {
    let fakes = try register()
    await settle()

    fakes.pasteboard.stage(payload: .text("from another app"))
    fakes.observer.simulateAppActivated()

    #expect(try activeModel().items.first?.previewText == "from another app")
  }

  @Test func pauseStopsCaptureAndResumeSkipsStaleChanges() async throws {
    let fakes = try register()
    let model = try activeModel()
    await settle()

    model.toggleCapturePaused()
    await settle()
    #expect(fakes.clock.sleeperCount == 0)
    #expect(commandKeys.contains("clipboard.resume"))

    fakes.pasteboard.stage(payload: .text("secret while paused"))
    await fakes.clock.advance(by: 30)
    #expect(fakes.pasteboard.readMetadataCount == 0)
    #expect(fakes.pasteboard.readPayloadCount == 0)
    #expect(model.items.isEmpty)

    model.toggleCapturePaused()
    await settle()
    #expect(fakes.clock.sleeperCount == 1)
    #expect(model.items.isEmpty)

    fakes.pasteboard.stage(payload: .text("fresh after resume"))
    await fakes.clock.advance(by: ClipboardOCRModel.activePollInterval)
    #expect(model.items.first?.previewText == "fresh after resume")
  }

  // MARK: OCR & FileDropReceiver

  @Test func ocrItemUsesDefaultLanguagesWritesResultAndEndsActivity() async throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(payload: .image(Data("polish-card".utf8)))
    model.checkPasteboardNow()
    await settle()
    let item = try #require(model.items.first)

    fakes.textRecognizer.setResult(
      .success(
        OCRResult(
          text: "Zażółć gęślą jaźń\nHello OCR",
          lineCount: 2,
          languages: ["pl-PL", "en-US"]
        )
      )
    )
    model.ocrItem(item)
    try await wait { fakes.textRecognizer.callCount == 1 }
    await settle()

    #expect(fakes.textRecognizer.callCount == 1)
    #expect(fakes.textRecognizer.lastLanguages == ["pl-PL", "en-US"])
    #expect(fakes.pasteboard.writtenStrings == ["Zażółć gęślą jaźń\nHello OCR"])
    #expect(hub.activities.ranked.isEmpty)
    #expect(!model.isRunningOCR)
    #expect(model.notice == "Copied OCR text (2 lines).")

    let readsBefore = fakes.pasteboard.readPayloadCount
    await fakes.clock.advance(by: ClipboardOCRModel.activePollInterval)
    #expect(fakes.pasteboard.readPayloadCount == readsBefore)
    #expect(model.items.count == 1)
    guard case .image(let info) = model.items[0].content else {
      Issue.record("Expected image item")
      return
    }
    #expect(info.ocrText == "Zażółć gęślą jaźń\nHello OCR")
  }

  @Test func ocrLatestImageScansOrNotifiesWhenEmpty() async throws {
    let fakes = try register()
    let model = try activeModel()

    model.ocrLatestImage()
    #expect(model.notice == "No image in clipboard history.")

    fakes.pasteboard.stage(payload: .image(Data("latest-image".utf8)))
    model.checkPasteboardNow()
    await settle()
    model.ocrLatestImage()
    try await wait { fakes.textRecognizer.callCount == 1 }
    await settle()

    #expect(fakes.textRecognizer.callCount == 1)
    #expect(fakes.pasteboard.writtenStrings.count == 1)
  }

  @Test func receiveDroppedFilesHandlesValidInvalidAndSymlinkInputs() async throws {
    let folder = try TemporaryFolder()
    let fakes = try register(maxImageByteCount: 64)
    let plugin = try #require(hub.plugins.activePlugin(id) as? ClipboardOCRPlugin)
    let model = try #require(plugin.model)

    let validFile = try folder.file("note.png", "small-png-bytes")
    plugin.receiveDroppedFiles([validFile])
    try await wait { fakes.textRecognizer.callCount == 1 }
    await settle()
    #expect(fakes.pasteboard.writtenStrings.count == 1)
    #expect(model.notice == "Copied OCR text (2 lines).")

    let symlink = folder.url.appending(path: "link.png")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: validFile)
    plugin.receiveDroppedFiles([symlink])
    try await wait { model.notice == OCRError.unreadableImage.errorDescription }
    #expect(fakes.textRecognizer.callCount == 1)
    #expect(model.notice == OCRError.unreadableImage.errorDescription)

    let textFile = try folder.file("notes.txt", "plain text")
    plugin.receiveDroppedFiles([textFile])
    #expect(model.notice == "Unsupported image file.")

    let missingFile = folder.url.appending(path: "missing.png")
    plugin.receiveDroppedFiles([missingFile])
    try await wait { model.notice != "Unsupported image file." }
    #expect(model.notice != nil)
    #expect(!model.isRunningOCR)

    let directory = folder.url.appending(path: "folder.png", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    plugin.receiveDroppedFiles([directory])
    try await wait { model.notice == OCRError.unreadableImage.errorDescription }
    #expect(model.notice == OCRError.unreadableImage.errorDescription)

    let oversized = try folder.file("big.png", String(repeating: "x", count: 128))
    plugin.receiveDroppedFiles([oversized])
    try await wait { model.notice == OCRError.imageTooLarge(maxBytes: 64).errorDescription }
    #expect(model.notice == OCRError.imageTooLarge(maxBytes: 64).errorDescription)

    fakes.textRecognizer.setResult(.failure(OCRError.noTextFound))
    plugin.receiveDroppedFiles([validFile])
    try await wait { model.notice == OCRError.noTextFound.errorDescription }
    #expect(model.notice == OCRError.noTextFound.errorDescription)
  }

  @Test func cancelOCRStopsInFlightJobWithoutWritingPasteboard() async throws {
    let fakes = try register()
    let model = try activeModel()

    fakes.pasteboard.stage(payload: .image(Data("slow-image".utf8)))
    model.checkPasteboardNow()
    await settle()
    let item = try #require(model.items.first)

    fakes.textRecognizer.setSuspended(true)
    model.ocrItem(item)
    try await wait { fakes.textRecognizer.pendingWaiterCount == 1 }
    #expect(model.isRunningOCR)
    #expect(commandKeys.contains("clipboard.ocr.cancel"))

    model.cancelOCR()
    await settle()

    #expect(!model.isRunningOCR)
    #expect(hub.activities.ranked.isEmpty)
    #expect(fakes.textRecognizer.cancelledCount == 1)
    #expect(fakes.pasteboard.writtenStrings.isEmpty)
  }

  @Test func ocrImageFilePickerRunsRecognizerOnChosenURL() async throws {
    let folder = try TemporaryFolder()
    let picked = try folder.file("picked.png", "picker-bytes")
    let fakes = try register()
    let model = try activeModel()
    fakes.workspace.pickedFiles = [picked]

    model.ocrImageFilePicker()
    try await wait { fakes.textRecognizer.callCount == 1 }
    await settle()

    #expect(fakes.workspace.chooseCount == 1)
    #expect(fakes.pasteboard.writtenStrings.count == 1)
  }

  // MARK: FileClipboardStorage Persistence & Security

  @Test func fileStorageEnforcesPermissionsHandlesCorruptJSONAndRejectsSymlinks() throws {
    let folder = try TemporaryFolder()
    let storageDir = folder.url.appending(path: "clipboard-store", directoryHint: .isDirectory)
    let storage = FileClipboardStorage(directory: storageDir)
    let itemID = UUID()
    let item = ClipboardItem(
      id: itemID,
      content: .text("stored safely"),
      contentHash: ClipboardItem.hash(for: .text("stored safely")),
      capturedAt: Date(timeIntervalSinceReferenceDate: 100)
    )
    let imageData = Data("binary-png-data".utf8)

    try storage.saveItems([item])
    try storage.saveImageData(imageData, for: itemID)

    let imagesDir = storageDir.appending(path: "images", directoryHint: .isDirectory)
    let historyURL = storageDir.appending(path: "history.json")
    let imageURL = imagesDir.appending(path: "\(itemID.uuidString).png")

    #expect(try posixPermissions(of: storageDir) == 0o700)
    #expect(try posixPermissions(of: imagesDir) == 0o700)
    #expect(try posixPermissions(of: historyURL) == 0o600)
    #expect(try posixPermissions(of: imageURL) == 0o600)

    #expect(storage.loadItems() == [item])
    #expect(storage.loadImageData(for: itemID) == imageData)

    storage.deleteImageData(for: itemID)
    #expect(storage.loadImageData(for: itemID) == nil)

    try storage.saveImageData(imageData, for: itemID)
    storage.deleteAll()
    #expect(storage.loadItems().isEmpty)
    #expect(storage.loadImageData(for: itemID) == nil)

    try Data("{not valid json".utf8).write(to: historyURL)
    #expect(storage.loadItems().isEmpty)

    // Symlinks must be refused for both reads and writes.
    let targetFile = try folder.file("target.bin", "secret")
    try FileManager.default.removeItem(at: historyURL)
    try FileManager.default.createSymbolicLink(at: historyURL, withDestinationURL: targetFile)
    #expect(storage.loadItems().isEmpty)
    #expect(throws: (any Error).self) {
      try storage.saveItems([item])
    }

    try FileManager.default.createSymbolicLink(at: imageURL, withDestinationURL: targetFile)
    #expect(storage.loadImageData(for: itemID) == nil)
    #expect(throws: (any Error).self) {
      try storage.saveImageData(imageData, for: itemID)
    }
  }

  private func posixPermissions(of url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require((attrs[.posixPermissions] as? NSNumber)?.intValue)
  }

  // MARK: macOS Real Adapters

  #if os(macOS)
    @Test func macPasteboardRoundTripsHandlesJPEGAndGuardsChangeCount() throws {
      let rawPasteboard = NSPasteboard.withUniqueName()
      defer { rawPasteboard.releaseGlobally() }
      let adapter = MacPasteboard(pasteboard: rawPasteboard, frontmostBundleID: { "com.test.app" })

      let initialCount = adapter.changeCount
      let textCount = adapter.writeString("hello mac")
      #expect(textCount > initialCount)
      #expect(adapter.readPayload(expectedChangeCount: textCount) == .text("hello mac"))
      #expect(adapter.readPayload(expectedChangeCount: textCount + 999) == nil)

      // Concealed type is exposed through metadata without inspecting payload.
      rawPasteboard.clearContents()
      let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
      rawPasteboard.setString("secret", forType: .string)
      rawPasteboard.setString("", forType: concealed)
      #expect(adapter.readMetadata().types.contains(concealed.rawValue))

      // Plain text must take precedence over TIFF previews.
      let pngData = try renderSolidPNG(width: 40, height: 20)
      let image = try #require(NSImage(data: pngData))
      let tiffData = try #require(image.tiffRepresentation)
      rawPasteboard.clearContents()
      rawPasteboard.setString("prefer text", forType: .string)
      rawPasteboard.setData(tiffData, forType: .tiff)
      #expect(adapter.readPayload(expectedChangeCount: adapter.changeCount) == .text("prefer text"))

      let imgCount = adapter.writeImageData(pngData)
      #expect(imgCount > textCount)
      #expect(rawPasteboard.types?.contains(.png) == true)
      #expect(adapter.readPayload(expectedChangeCount: imgCount) == .image(pngData))

      let jpegData = try renderSolidJPEG(width: 40, height: 20)
      _ = adapter.writeImageData(jpegData)
      #expect(rawPasteboard.types?.contains(NSPasteboard.PasteboardType("public.jpeg")) == true)
    }

    @Test func imageThumbnailerScalesSwapsOrientationAndEnforcesLimits() async throws {
      let pngData = try renderSolidPNG(width: 400, height: 200)
      let thumbnailer = ImageThumbnailer()

      let processed = try #require(
        await thumbnailer.processImageData(
          pngData,
          maxThumbnailPixels: 160,
          maxInputBytes: 1024 * 1024,
          maxPixelCount: 64_000_000,
          maxStoredBytes: 8 * 1024 * 1024
        )
      )
      #expect(processed.width == 400)
      #expect(processed.height == 200)
      let thumbImage = try #require(NSImage(data: processed.thumbnailPNG))
      let thumbRep = try #require(thumbImage.representations.first)
      #expect(max(thumbRep.pixelsWide, thumbRep.pixelsHigh) <= 160)

      // Rejects images exceeding maxPixelCount without decoding full raster.
      let rejectedPixels = await thumbnailer.processImageData(
        pngData,
        maxThumbnailPixels: 160,
        maxInputBytes: 1024 * 1024,
        maxPixelCount: 10_000,
        maxStoredBytes: 8 * 1024 * 1024
      )
      #expect(rejectedPixels == nil)

      // EXIF orientation 6 swaps 400x200 -> 200x400.
      let oriented = try renderOrientedJPEG(width: 400, height: 200, orientation: 6)
      let rotated = try #require(
        await thumbnailer.processImageData(
          oriented,
          maxThumbnailPixels: 160,
          maxInputBytes: 1024 * 1024,
          maxPixelCount: 64_000_000,
          maxStoredBytes: 8 * 1024 * 1024
        )
      )
      #expect(rotated.width == 200)
      #expect(rotated.height == 400)

      // Enforces maxStoredBytes cap via JPEG fallback when PNG exceeds the cap,
      // and returns nil when cap is impossibly small.
      let noisyPNG = try renderNoisyPNG(width: 400, height: 200)
      let cap = max(noisyPNG.count / 2, 1)
      let capped = try #require(
        await thumbnailer.processImageData(
          noisyPNG,
          maxThumbnailPixels: 160,
          maxInputBytes: 2 * 1024 * 1024,
          maxPixelCount: 64_000_000,
          maxStoredBytes: cap
        )
      )
      #expect(capped.storedData.count <= cap)
      #expect(capped.storedData.prefix(3) == Data([0xFF, 0xD8, 0xFF]))

      let impossible = await thumbnailer.processImageData(
        pngData,
        maxThumbnailPixels: 160,
        maxInputBytes: 1024 * 1024,
        maxPixelCount: 64_000_000,
        maxStoredBytes: 16
      )
      #expect(impossible == nil)
    }

    @Test func visionTextRecognizerRejectsOversizedDimensions() async throws {
      let smallPNG = try renderSolidPNG(width: 400, height: 200)
      let strictRecognizer = VisionTextRecognizer(maxPixelCount: 10_000)
      await #expect(throws: OCRError.imageDimensionsTooLarge) {
        _ = try await strictRecognizer.recognizeText(in: smallPNG, languages: ["en-US"])
      }
    }

    /// Runs the real Vision text recognizer. GitHub's virtualized macOS runners cannot run it
    /// (`VNRecognizeTextRequest` fails there), so it is skipped on Actions and runs on a real Mac.
    @Test(
      .disabled(
        if: ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil,
        "Vision text recognition is unavailable on virtualized CI runners"))
    func visionTextRecognizerExtractsText() async throws {
      let pngData = try renderTextPNG(
        lines: ["Zażółć gęślą jaźń", "NotchRig OCR"],
        width: 800,
        height: 240,
        fontSize: 44
      )
      let result = try await VisionTextRecognizer().recognizeText(
        in: pngData,
        languages: ["pl-PL", "en-US"]
      )
      let folded = result.text.folding(
        options: [.caseInsensitive, .diacriticInsensitive],
        locale: Locale(identifier: "pl_PL")
      ).replacingOccurrences(of: "ł", with: "l")

      #expect(result.text.contains("Notch"))
      #expect(result.text.contains("OCR"))
      #expect(folded.contains("zazolc"))
      #expect(folded.contains("gesla"))
      #expect(folded.contains("jazn"))
    }

    private func renderSolidPNG(width: Int, height: Int) throws -> Data {
      let rep = try makeBitmapRep(width: width, height: height)
      let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      NSColor.systemBlue.setFill()
      NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
      NSGraphicsContext.restoreGraphicsState()
      return try #require(rep.representation(using: .png, properties: [:]))
    }

    private func renderSolidJPEG(width: Int, height: Int) throws -> Data {
      let rep = try makeBitmapRep(width: width, height: height)
      let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      NSColor.systemRed.setFill()
      NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
      NSGraphicsContext.restoreGraphicsState()
      return try #require(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]))
    }

    private func renderNoisyPNG(width: Int, height: Int) throws -> Data {
      let rep = try makeBitmapRep(width: width, height: height)
      let bytes = try #require(rep.bitmapData)
      var state: UInt64 = 0x9E37_79B9_7F4A_7C15
      for offset in stride(from: 0, to: width * height * 4, by: 4) {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        bytes[offset] = UInt8((state >> 32) & 0xFF)
        bytes[offset + 1] = UInt8((state >> 40) & 0xFF)
        bytes[offset + 2] = UInt8((state >> 48) & 0xFF)
        bytes[offset + 3] = 255
      }
      return try #require(rep.representation(using: .png, properties: [:]))
    }

    private func renderOrientedJPEG(
      width: Int,
      height: Int,
      orientation: UInt32
    ) throws -> Data {
      let rep = try makeBitmapRep(width: width, height: height)
      let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      NSColor.systemGreen.setFill()
      NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
      NSGraphicsContext.restoreGraphicsState()
      let cgImage = try #require(rep.cgImage)

      let output = NSMutableData()
      let destination = try #require(
        CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
      )
      let properties: [CFString: Any] = [
        kCGImagePropertyOrientation: orientation,
        kCGImageDestinationLossyCompressionQuality: 0.85,
      ]
      CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
      #expect(CGImageDestinationFinalize(destination))
      return output as Data
    }

    private func renderTextPNG(
      lines: [String],
      width: Int,
      height: Int,
      fontSize: CGFloat
    ) throws -> Data {
      let rep = try makeBitmapRep(width: width, height: height)
      let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context

      NSColor.white.setFill()
      NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
        .foregroundColor: NSColor.black,
      ]
      let lineHeight = fontSize * 1.45
      let startY = CGFloat(height) - 48 - fontSize
      for (index, line) in lines.enumerated() {
        let origin = NSPoint(x: 36, y: startY - CGFloat(index) * lineHeight)
        NSAttributedString(string: line, attributes: attributes).draw(at: origin)
      }

      NSGraphicsContext.restoreGraphicsState()
      return try #require(rep.representation(using: .png, properties: [:]))
    }

    private func makeBitmapRep(width: Int, height: Int) throws -> NSBitmapImageRep {
      let rep = try #require(
        NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: width,
          pixelsHigh: height,
          bitsPerSample: 8,
          samplesPerPixel: 4,
          hasAlpha: true,
          isPlanar: false,
          colorSpaceName: .deviceRGB,
          bytesPerRow: 0,
          bitsPerPixel: 0
        )
      )
      rep.size = NSSize(width: width, height: height)
      return rep
    }
  #endif
}
