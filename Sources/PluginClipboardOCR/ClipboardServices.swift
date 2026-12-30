import Foundation
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Typed content read from the pasteboard after passing privacy filtering.
enum PasteboardPayload: Equatable, Sendable {
  case empty
  case text(String)
  case link(URL)
  case image(Data)
}

/// Abstracts the system pasteboard so capture and self-write suppression are testable.
@MainActor
protocol ClipboardPasteboard: AnyObject {
  var changeCount: Int { get }
  func readMetadata() -> PasteboardMetadata
  func readPayload(expectedChangeCount: Int) -> PasteboardPayload?
  @discardableResult func writeString(_ string: String) -> Int
  @discardableResult func writeImageData(_ data: Data) -> Int
}

/// Observes app-activation and system sleep/wake notifications that adjust pasteboard polling.
@MainActor
protocol ClipboardEnvironmentObserver: AnyObject {
  func start(
    onAppActivated: @escaping @MainActor () -> Void,
    onWillSleep: @escaping @MainActor () -> Void,
    onDidWake: @escaping @MainActor () -> Void
  )
  func stop()
}

/// Normalized image representation and thumbnail produced before storing a clipboard image.
struct ProcessedImage: Equatable, Sendable {
  let width: Int
  let height: Int
  let byteCount: Int
  let thumbnailPNG: Data
  let storedData: Data
}

/// Validates, normalizes and thumbnails raw image bytes.
protocol ImageProcessor: Sendable {
  func processImageData(
    _ data: Data,
    maxThumbnailPixels: Int,
    maxInputBytes: Int,
    maxPixelCount: Int,
    maxStoredBytes: Int
  ) async -> ProcessedImage?
}

/// Text recognized offline from an image.
struct OCRResult: Equatable, Sendable {
  let text: String
  let lineCount: Int
  let languages: [String]
}

/// Errors surfaced when an image cannot be prepared or yields no text.
enum OCRError: Error, Equatable, LocalizedError, Sendable {
  case emptyImageData
  case unreadableImage
  case noTextFound
  case imageTooLarge(maxBytes: Int)
  case imageDimensionsTooLarge
  case unsupportedFileType
  case recognitionFailed(String)

  var errorDescription: String? {
    switch self {
    case .emptyImageData:
      L10n.string("The selected image is empty.")
    case .unreadableImage:
      L10n.string("Could not read image data.")
    case .noTextFound:
      L10n.string("No text found in image.")
    case .imageTooLarge(let maxBytes):
      L10n.format("Image exceeds the %lld MB size limit.", maxBytes / (1024 * 1024))
    case .imageDimensionsTooLarge:
      L10n.string("Image dimensions exceed the safety limit.")
    case .unsupportedFileType:
      L10n.string("Unsupported image file.")
    case .recognitionFailed(let reason):
      L10n.format("OCR failed: %@", reason)
    }
  }
}

/// Performs offline text recognition on image bytes.
protocol TextRecognizer: Sendable {
  func recognizeText(in imageData: Data, languages: [String]) async throws -> OCRResult
}

/// Persists clipboard history metadata and full-resolution image blobs locally.
protocol ClipboardStorage: Sendable {
  func loadItems() -> [ClipboardItem]
  func saveItems(_ items: [ClipboardItem]) throws
  func saveImageData(_ data: Data, for id: UUID) throws
  func loadImageData(for id: UUID) -> Data?
  func deleteImageData(for id: UUID)
  func deleteAll()
}

/// Launches safe external links and presents the image file picker.
@MainActor
protocol ClipboardWorkspace: AnyObject {
  @discardableResult func openURL(_ url: URL) -> Bool
  func chooseImageFiles() async -> [URL]
}

/// Clock and sleeper used for polling, retention and transient notices.
struct ClipboardTimeSource: Sendable {
  var now: @MainActor @Sendable () -> Date
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}

/// Dependency container injected into `ClipboardOCRModel` and `ClipboardOCRPlugin`.
struct ClipboardServices {
  var pasteboard: any ClipboardPasteboard
  var environmentObserver: any ClipboardEnvironmentObserver
  var storage: any ClipboardStorage
  var imageProcessor: any ImageProcessor
  var textRecognizer: any TextRecognizer
  var workspace: any ClipboardWorkspace
  var screenOCR: ScreenOCRServices
  var time: ClipboardTimeSource
  var maxImageByteCount: Int
  var maxThumbnailPixels: Int
  var maxImagePixelCount: Int
  var maxStoredImageByteCount: Int

  init(
    pasteboard: any ClipboardPasteboard,
    environmentObserver: any ClipboardEnvironmentObserver,
    storage: any ClipboardStorage,
    imageProcessor: any ImageProcessor,
    textRecognizer: any TextRecognizer,
    workspace: any ClipboardWorkspace,
    screenOCR: ScreenOCRServices,
    time: ClipboardTimeSource,
    maxImageByteCount: Int = 16 * 1024 * 1024,
    maxThumbnailPixels: Int = 160,
    maxImagePixelCount: Int = 64_000_000,
    maxStoredImageByteCount: Int = 8 * 1024 * 1024
  ) {
    self.pasteboard = pasteboard
    self.environmentObserver = environmentObserver
    self.storage = storage
    self.imageProcessor = imageProcessor
    self.textRecognizer = textRecognizer
    self.workspace = workspace
    self.screenOCR = screenOCR
    self.time = time
    self.maxImageByteCount = maxImageByteCount
    self.maxThumbnailPixels = maxThumbnailPixels
    self.maxImagePixelCount = maxImagePixelCount
    self.maxStoredImageByteCount = maxStoredImageByteCount
  }
}

/// File-backed clipboard history storage with strict POSIX permissions and symlink checks.
final class FileClipboardStorage: ClipboardStorage {
  private enum StorageError: Error {
    case symbolicLinkNotAllowed
    case writeFailed
  }

  private static let historyFileName = "history.json"
  private static let imagesDirectoryName = "images"
  private static let directoryPermissions = 0o700
  private static let filePermissions = 0o600

  let directory: URL
  private let lock = Mutex<Int>(0)

  init(directory: URL = FileClipboardStorage.defaultDirectoryURL()) {
    self.directory = directory
  }

  static func defaultDirectoryURL() -> URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    return
      base
      .appendingPathComponent("NotchRig", isDirectory: true)
      .appendingPathComponent("PluginClipboardOCR", isDirectory: true)
  }

  func loadItems() -> [ClipboardItem] {
    lock.withLock { _ in
      let fileManager = FileManager.default
      let historyURL = historyFileURL()
      guard !Self.isSymbolicLink(at: directory, fileManager: fileManager),
        !Self.isSymbolicLink(at: historyURL, fileManager: fileManager),
        let data = try? Data(contentsOf: historyURL),
        let items = try? JSONDecoder().decode([ClipboardItem].self, from: data)
      else {
        return []
      }
      return items
    }
  }

  func saveItems(_ items: [ClipboardItem]) throws {
    try lock.withLock { _ in
      let fileManager = FileManager.default
      try Self.ensureDirectory(directory, fileManager: fileManager)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let data = try encoder.encode(items)
      try Self.writeAtomically(data, to: historyFileURL(), fileManager: fileManager)
    }
  }

  func saveImageData(_ data: Data, for id: UUID) throws {
    try lock.withLock { _ in
      let fileManager = FileManager.default
      try Self.ensureDirectory(directory, fileManager: fileManager)
      let imagesDir = imagesDirectoryURL()
      try Self.ensureDirectory(imagesDir, fileManager: fileManager)
      try Self.writeAtomically(data, to: imageFileURL(for: id), fileManager: fileManager)
    }
  }

  func loadImageData(for id: UUID) -> Data? {
    lock.withLock { _ in
      let fileManager = FileManager.default
      let imagesDir = imagesDirectoryURL()
      let fileURL = imageFileURL(for: id)
      guard !Self.isSymbolicLink(at: directory, fileManager: fileManager),
        !Self.isSymbolicLink(at: imagesDir, fileManager: fileManager),
        !Self.isSymbolicLink(at: fileURL, fileManager: fileManager)
      else {
        return nil
      }
      return try? Data(contentsOf: fileURL)
    }
  }

  func deleteImageData(for id: UUID) {
    lock.withLock { _ in
      let fileManager = FileManager.default
      let fileURL = imageFileURL(for: id)
      guard !Self.isSymbolicLink(at: directory, fileManager: fileManager),
        !Self.isSymbolicLink(at: imagesDirectoryURL(), fileManager: fileManager)
      else {
        return
      }
      try? fileManager.removeItem(at: fileURL)
    }
  }

  func deleteAll() {
    lock.withLock { _ in
      let fileManager = FileManager.default
      guard !Self.isSymbolicLink(at: directory, fileManager: fileManager) else {
        return
      }
      try? fileManager.removeItem(at: historyFileURL())
      let imagesDir = imagesDirectoryURL()
      guard !Self.isSymbolicLink(at: imagesDir, fileManager: fileManager),
        let contents = try? fileManager.contentsOfDirectory(
          at: imagesDir,
          includingPropertiesForKeys: nil
        )
      else {
        return
      }
      for entry in contents {
        try? fileManager.removeItem(at: entry)
      }
    }
  }

  private func historyFileURL() -> URL {
    directory.appendingPathComponent(Self.historyFileName, isDirectory: false)
  }

  private func imagesDirectoryURL() -> URL {
    directory.appendingPathComponent(Self.imagesDirectoryName, isDirectory: true)
  }

  private func imageFileURL(for id: UUID) -> URL {
    imagesDirectoryURL().appendingPathComponent("\(id.uuidString).png", isDirectory: false)
  }

  private static func ensureDirectory(_ url: URL, fileManager: FileManager) throws {
    if isSymbolicLink(at: url, fileManager: fileManager) {
      throw StorageError.symbolicLinkNotAllowed
    }
    if !fileManager.fileExists(atPath: url.path) {
      try fileManager.createDirectory(
        at: url,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: directoryPermissions]
      )
    }
    try fileManager.setAttributes(
      [.posixPermissions: directoryPermissions],
      ofItemAtPath: url.path
    )
  }

  private static func writeAtomically(_ data: Data, to url: URL, fileManager: FileManager) throws {
    if isSymbolicLink(at: url, fileManager: fileManager) {
      throw StorageError.symbolicLinkNotAllowed
    }
    // Write into a `0600` sibling and rename it into place. `Data.write(.atomic)` would create the
    // file at the default `0644` first, leaving the clipboard history briefly world-readable, and a
    // failure between the write and a later `setAttributes` would leave it that way.
    let directory = url.deletingLastPathComponent()
    let temporary = directory.appendingPathComponent(
      ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    let descriptor = temporary.path.withCString {
      open($0, O_WRONLY | O_CREAT | O_EXCL, mode_t(filePermissions))
    }
    guard descriptor >= 0 else { throw StorageError.writeFailed }
    var shouldRemove = true
    defer {
      close(descriptor)
      if shouldRemove {
        try? fileManager.removeItem(at: temporary)
      }
    }
    var remaining = data[...]
    while !remaining.isEmpty {
      let written = remaining.withUnsafeBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return write(descriptor, base, raw.count)
      }
      if written < 0 {
        if errno == EINTR { continue }
        throw StorageError.writeFailed
      }
      remaining = remaining.dropFirst(written)
    }
    guard fsync(descriptor) == 0 else { throw StorageError.writeFailed }
    guard rename(temporary.path, url.path) == 0 else { throw StorageError.writeFailed }
    shouldRemove = false
  }

  private static func isSymbolicLink(at url: URL, fileManager: FileManager) -> Bool {
    guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
      return false
    }
    return (attributes[.type] as? FileAttributeType) == .typeSymbolicLink
  }
}
