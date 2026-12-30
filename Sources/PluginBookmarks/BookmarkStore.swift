import Foundation

struct BookmarkStoreLoad {
  var library: BookmarkLibrary
  /// The file could not be read; it was set aside and the library starts empty.
  var recoveredFromDamage = false
}

/// Where the library lives between launches. Tests replace it.
@MainActor
protocol BookmarkStore: AnyObject {
  /// Never throws: a missing file is an empty library and a damaged one is set aside.
  func load() -> BookmarkStoreLoad
  func save(_ library: BookmarkLibrary) throws
}

/// The library as one JSON file in `~/Library/Application Support/NotchRig/PluginBookmarks`.
///
/// Reads and writes are synchronous on the main actor. The file stays well under a megabyte at the
/// 5000-bookmark limit and is written only after a user action.
@MainActor
final class FileBookmarkStore: BookmarkStore {
  enum StorageError: Error, Equatable {
    case symbolicLink
    case newerVersion
  }

  static let fileName = "bookmarks.json"
  static let damagedFileName = "bookmarks.damaged.json"
  static let currentVersion = 1

  private struct File: Codable {
    var version: Int
    var folders: [BookmarkFolder]
    var bookmarks: [Bookmark]
  }

  let directory: URL
  private let fileManager: FileManager

  init(directory: URL = FileBookmarkStore.defaultDirectory(), fileManager: FileManager = .default) {
    self.directory = directory
    self.fileManager = fileManager
  }

  static func defaultDirectory() -> URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return
      base
      .appending(path: "NotchRig", directoryHint: .isDirectory)
      .appending(path: "PluginBookmarks", directoryHint: .isDirectory)
  }

  private var fileURL: URL {
    directory.appending(path: Self.fileName, directoryHint: .notDirectory)
  }

  func load() -> BookmarkStoreLoad {
    guard !isSymbolicLink(directory), !isSymbolicLink(fileURL) else {
      return BookmarkStoreLoad(library: BookmarkLibrary())
    }
    guard fileManager.fileExists(atPath: fileURL.path) else {
      return BookmarkStoreLoad(library: BookmarkLibrary())
    }
    do {
      let data = try Data(contentsOf: fileURL)
      let file = try Self.decoder.decode(File.self, from: data)
      guard file.version <= Self.currentVersion else { throw StorageError.newerVersion }
      return BookmarkStoreLoad(
        library: BookmarkLibrary(sanitizing: file.folders, bookmarks: file.bookmarks))
    } catch {
      setAsideDamagedFile()
      return BookmarkStoreLoad(library: BookmarkLibrary(), recoveredFromDamage: true)
    }
  }

  func save(_ library: BookmarkLibrary) throws {
    guard !isSymbolicLink(directory), !isSymbolicLink(fileURL) else {
      throw StorageError.symbolicLink
    }
    try ensureDirectory()
    let file = File(
      version: Self.currentVersion, folders: library.folders, bookmarks: library.bookmarks)
    try writeAtomically(try Self.encoder.encode(file), to: fileURL)
  }

  // MARK: Private

  private static var encoder: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }

  private static var decoder: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }

  private func isSymbolicLink(_ url: URL) -> Bool {
    guard let attributes = try? fileManager.attributesOfItem(atPath: url.path)
    else { return false }
    return (attributes[.type] as? FileAttributeType) == .typeSymbolicLink
  }

  private func ensureDirectory() throws {
    if !fileManager.fileExists(atPath: directory.path) {
      try fileManager.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
    }
  }

  /// Writes a private temporary file next to the target and swaps it in, so a crash leaves either
  /// the old file or the new one.
  private func writeAtomically(_ data: Data, to url: URL) throws {
    let temporary = directory.appending(
      path: ".\(Self.fileName).\(UUID().uuidString).tmp", directoryHint: .notDirectory)
    guard
      fileManager.createFile(
        atPath: temporary.path,
        contents: data,
        attributes: [.posixPermissions: 0o600]
      )
    else {
      throw CocoaError(.fileWriteUnknown)
    }
    do {
      if fileManager.fileExists(atPath: url.path) {
        _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
      } else {
        try fileManager.moveItem(at: temporary, to: url)
      }
    } catch {
      try? fileManager.removeItem(at: temporary)
      throw error
    }
  }

  /// Keeps a file that cannot be read so that the next save does not destroy it, and any copy
  /// that an earlier damage left.
  private func setAsideDamagedFile() {
    var target = directory.appending(path: Self.damagedFileName, directoryHint: .notDirectory)
    var copy = 1
    while fileManager.fileExists(atPath: target.path) {
      copy += 1
      target = directory.appending(
        path: "bookmarks.damaged.\(copy).json", directoryHint: .notDirectory)
    }
    try? fileManager.moveItem(at: fileURL, to: target)
  }
}
