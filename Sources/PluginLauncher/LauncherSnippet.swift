import Foundation

/// A reusable text snippet inserted via the clipboard (`PLG-UTIL-08`).
public struct LauncherSnippet: Identifiable, Codable, Hashable, Sendable {
  public let id: UUID
  public var title: String
  public var keyword: String
  public var body: String
  public let createdAt: Date
  public var updatedAt: Date

  public init(
    id: UUID,
    title: String,
    keyword: String = "",
    body: String,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.id = id
    self.title = title
    self.keyword = keyword
    self.body = body
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  var previewText: String {
    let line = LauncherText.singleLine(body, limit: 80)
    return keyword.isEmpty ? line : "\(keyword) · \(line)"
  }

  func asItem() -> LauncherItem {
    LauncherItem(
      id: "snippet:\(id.uuidString)",
      kind: .snippet,
      title: title,
      subtitle: previewText,
      keywords: keyword.isEmpty ? [] : [keyword],
      systemImage: "text.quote",
      payload: .snippet(id: id, body: body)
    )
  }
}

/// Editable fields supplied when adding or updating a snippet.
public struct LauncherSnippetDraft: Equatable, Sendable {
  public var title: String
  public var keyword: String
  public var body: String

  public init(title: String, keyword: String = "", body: String) {
    self.title = title
    self.keyword = keyword
    self.body = body
  }
}

/// Value-type collection enforcing snippet sanitization, bounds, and deterministic sorting.
public struct LauncherSnippetLibrary: Equatable, Sendable {
  public static let maximumSnippets = 500

  public enum Failure: Error, Equatable, Sendable {
    case invalidTitle
    case invalidBody
    case libraryFull
    case snippetNotFound
  }

  /// Most recently updated first; equal timestamps tie-break on UUID string.
  public private(set) var snippets: [LauncherSnippet] = []

  public init() {}

  /// Sanitizes decoded snippets: drops empty/invalid entries, deduplicates IDs, caps count.
  public init(sanitizing rawSnippets: [LauncherSnippet]) {
    var seenIDs: Set<UUID> = []
    for var snippet in rawSnippets.prefix(Self.maximumSnippets) {
      let cleanTitle = LauncherText.title(snippet.title)
      let cleanBody = LauncherText.body(snippet.body)
      guard !cleanTitle.isEmpty,
        !cleanBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        seenIDs.insert(snippet.id).inserted
      else { continue }
      snippet.title = cleanTitle
      snippet.keyword = LauncherText.keyword(snippet.keyword)
      snippet.body = cleanBody
      snippets.append(snippet)
    }
    sort()
  }

  public func snippet(_ id: LauncherSnippet.ID) -> LauncherSnippet? {
    snippets.first { $0.id == id }
  }

  @discardableResult
  public mutating func add(
    _ draft: LauncherSnippetDraft,
    now: Date,
    id: UUID
  ) throws(Failure) -> LauncherSnippet {
    guard snippets.count < Self.maximumSnippets else { throw .libraryFull }
    let cleanTitle = LauncherText.title(draft.title)
    let cleanBody = LauncherText.body(draft.body)
    guard !cleanTitle.isEmpty else { throw .invalidTitle }
    guard !cleanBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw .invalidBody
    }
    let snippet = LauncherSnippet(
      id: id,
      title: cleanTitle,
      keyword: LauncherText.keyword(draft.keyword),
      body: cleanBody,
      createdAt: now,
      updatedAt: now
    )
    snippets.append(snippet)
    sort()
    return snippet
  }

  public mutating func update(
    _ id: LauncherSnippet.ID,
    with draft: LauncherSnippetDraft,
    now: Date
  ) throws(Failure) {
    guard let index = snippets.firstIndex(where: { $0.id == id }) else {
      throw .snippetNotFound
    }
    let cleanTitle = LauncherText.title(draft.title)
    let cleanBody = LauncherText.body(draft.body)
    guard !cleanTitle.isEmpty else { throw .invalidTitle }
    guard !cleanBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw .invalidBody
    }
    snippets[index].title = cleanTitle
    snippets[index].keyword = LauncherText.keyword(draft.keyword)
    snippets[index].body = cleanBody
    snippets[index].updatedAt = now
    sort()
  }

  public mutating func delete(_ id: LauncherSnippet.ID) throws(Failure) {
    guard let index = snippets.firstIndex(where: { $0.id == id }) else {
      throw .snippetNotFound
    }
    snippets.remove(at: index)
  }

  private mutating func sort() {
    snippets.sort {
      $0.updatedAt == $1.updatedAt
        ? $0.id.uuidString < $1.id.uuidString
        : $0.updatedAt > $1.updatedAt
    }
  }
}

/// Result of loading snippets from persistence.
public struct SnippetStoreLoad: Equatable, Sendable {
  public var library: LauncherSnippetLibrary
  public var recoveredFromDamage: Bool
  public var refusedSymbolicLink: Bool
  /// The file exists but was written by a newer version, or is too large to read. It is left
  /// untouched and saving stays blocked, so an older build cannot overwrite data it cannot parse.
  public var isReadOnly: Bool

  public init(
    library: LauncherSnippetLibrary,
    recoveredFromDamage: Bool = false,
    refusedSymbolicLink: Bool = false,
    isReadOnly: Bool = false
  ) {
    self.library = library
    self.recoveredFromDamage = recoveredFromDamage
    self.refusedSymbolicLink = refusedSymbolicLink
    self.isReadOnly = isReadOnly
  }
}

/// Persistence boundary for snippets. Tests replace it with an in-memory fake.
@MainActor
public protocol SnippetStore: AnyObject {
  func load() -> SnippetStoreLoad
  func save(_ library: LauncherSnippetLibrary) throws
}

/// Atomic JSON snippet store in a `0700` directory and `0600` file with symlink refusal.
@MainActor
public final class FileSnippetStore: SnippetStore {
  public enum StorageError: Error, Equatable, Sendable {
    case symbolicLink
    case newerVersion
    case fileTooLarge
    case notRegularFile
  }

  public static let fileName = "snippets.json"
  public static let damagedFileName = "snippets.damaged.json"
  public static let currentVersion = 1
  public static let maximumFileBytes = 8 * 1024 * 1024

  private struct FileEnvelope: Codable {
    var version: Int
    var snippets: [LauncherSnippet]
  }

  public let directory: URL
  private let fileManager: FileManager

  public init(
    directory: URL = FileSnippetStore.defaultDirectory(),
    fileManager: FileManager = .default
  ) {
    self.directory = directory
    self.fileManager = fileManager
  }

  public static func defaultDirectory() -> URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return
      base
      .appending(path: "NotchRig", directoryHint: .isDirectory)
      .appending(path: "PluginLauncher", directoryHint: .isDirectory)
  }

  private var fileURL: URL {
    directory.appending(path: Self.fileName, directoryHint: .notDirectory)
  }

  public func load() -> SnippetStoreLoad {
    guard !isSymbolicLink(directory), !isSymbolicLink(fileURL) else {
      return SnippetStoreLoad(library: LauncherSnippetLibrary(), refusedSymbolicLink: true)
    }
    guard fileManager.fileExists(atPath: fileURL.path) else {
      return SnippetStoreLoad(library: LauncherSnippetLibrary())
    }
    do {
      let attributes = try fileManager.attributesOfItem(atPath: fileURL.path)
      guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
        throw StorageError.notRegularFile
      }
      if let size = attributes[.size] as? Int, size > Self.maximumFileBytes {
        throw StorageError.fileTooLarge
      }
      let data = try Data(contentsOf: fileURL)
      guard data.count <= Self.maximumFileBytes else {
        throw StorageError.fileTooLarge
      }
      let envelope = try Self.decoder.decode(FileEnvelope.self, from: data)
      guard envelope.version <= Self.currentVersion else {
        throw StorageError.newerVersion
      }
      return SnippetStoreLoad(library: LauncherSnippetLibrary(sanitizing: envelope.snippets))
    } catch StorageError.newerVersion, StorageError.fileTooLarge {
      // Not damage: a newer build wrote this file, or it is simply too big to read. Renaming it
      // would hide it from that build, and the empty library that follows would then overwrite it
      // on the next save. Leave the file alone and refuse to write over it.
      return SnippetStoreLoad(library: LauncherSnippetLibrary(), isReadOnly: true)
    } catch {
      setAsideDamagedFile()
      return SnippetStoreLoad(library: LauncherSnippetLibrary(), recoveredFromDamage: true)
    }
  }

  public func save(_ library: LauncherSnippetLibrary) throws {
    guard !isSymbolicLink(directory), !isSymbolicLink(fileURL) else {
      throw StorageError.symbolicLink
    }
    try ensureDirectory()
    let envelope = FileEnvelope(version: Self.currentVersion, snippets: library.snippets)
    let encoded = try Self.encoder.encode(envelope)
    guard encoded.count <= Self.maximumFileBytes else {
      throw StorageError.fileTooLarge
    }
    try writeAtomically(encoded, to: fileURL)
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
    guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
      return false
    }
    return (attributes[.type] as? FileAttributeType) == .typeSymbolicLink
  }

  private func ensureDirectory() throws {
    if !fileManager.fileExists(atPath: directory.path) {
      try fileManager.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
    } else {
      try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }
  }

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
      try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    } catch {
      try? fileManager.removeItem(at: temporary)
      throw error
    }
  }

  private func setAsideDamagedFile() {
    guard !isSymbolicLink(directory), !isSymbolicLink(fileURL) else { return }
    var target = directory.appending(path: Self.damagedFileName, directoryHint: .notDirectory)
    var copy = 1
    while fileManager.fileExists(atPath: target.path) {
      copy += 1
      target = directory.appending(
        path: "snippets.damaged.\(copy).json", directoryHint: .notDirectory)
    }
    try? fileManager.moveItem(at: fileURL, to: target)
  }
}
