import Foundation
import NotchSHA256

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Bounded in-memory and optional on-disk LRU cache for LRCLIB lookup results.
actor LyricsCache {
  struct Stats: Equatable, Sendable {
    let memoryCount: Int
    let memoryBytes: Int
    let diskCount: Int
    let diskBytes: Int
  }

  private struct MemoryEntry: Sendable {
    let content: LyricsContent
    let storedAt: Date
    let byteSize: Int
    var accessSequence: UInt64
  }

  private struct DiskEnvelope: Codable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let cacheKey: String
    let storedAt: Date
    let lastAccessedAt: Date
    let content: LyricsContent
  }

  private struct DiskFileInfo {
    let url: URL
    let name: String
    let byteSize: Int
    let lastAccessedAt: Date
  }

  private let directory: URL?
  private let maxMemoryEntries: Int
  private let maxMemoryBytes: Int
  private let maxDiskEntries: Int
  private let maxDiskBytes: Int
  private let maxSingleEntryBytes: Int
  private let notFoundTTL: TimeInterval
  private let now: @Sendable () -> Date

  private var memoryEntries: [String: MemoryEntry] = [:]
  private var memoryBytes = 0
  private var nextSequence: UInt64 = 0

  init(
    directory: URL? = nil,
    maxMemoryEntries: Int = 64,
    maxMemoryBytes: Int = 2 * 1024 * 1024,
    maxDiskEntries: Int = 200,
    maxDiskBytes: Int = 8 * 1024 * 1024,
    maxSingleEntryBytes: Int = 512 * 1024,
    notFoundTTL: TimeInterval = 24 * 60 * 60,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.directory = directory
    self.maxMemoryEntries = max(0, maxMemoryEntries)
    self.maxMemoryBytes = max(0, maxMemoryBytes)
    self.maxDiskEntries = max(0, maxDiskEntries)
    self.maxDiskBytes = max(0, maxDiskBytes)
    self.maxSingleEntryBytes = max(0, maxSingleEntryBytes)
    self.notFoundTTL = max(0, notFoundTTL)
    self.now = now
  }

  static func cacheFileName(for cacheKey: String) -> String {
    "\(NotchSHA256.hexDigest(cacheKey)).json"
  }

  static func isSafeCacheFileName(_ name: String) -> Bool {
    let utf8 = Array(name.utf8)
    guard utf8.count == 69 else { return false }
    let jsonSuffix: [UInt8] = [0x2e, 0x6a, 0x73, 0x6f, 0x6e]
    guard Array(utf8[64..<69]) == jsonSuffix else { return false }
    for byte in utf8[0..<64] {
      let isDigit = byte >= 0x30 && byte <= 0x39
      let isLowerHex = byte >= 0x61 && byte <= 0x66
      if !isDigit && !isLowerHex { return false }
    }
    return true
  }

  func load(for query: LyricsTrackQuery) -> LyricsContent? {
    let key = query.cacheKey
    let currentNow = now()

    if var entry = memoryEntries[key] {
      if isExpired(content: entry.content, storedAt: entry.storedAt, at: currentNow) {
        removeMemoryEntry(forKey: key)
        removeDiskFile(forKey: key)
        return nil
      }
      entry.accessSequence = allocateSequence()
      memoryEntries[key] = entry
      return entry.content
    }

    guard let fileURL = safeCacheFileURL(forKey: key),
      !Self.isSymbolicLink(fileURL),
      let byteSize = Self.regularFileSize(fileURL),
      byteSize <= maxSingleEntryBytes
    else {
      if let fileURL = safeCacheFileURL(forKey: key),
        !Self.isSymbolicLink(fileURL),
        Self.regularFileSize(fileURL) != nil
      {
        try? FileManager.default.removeItem(at: fileURL)
      }
      return nil
    }

    guard
      let data = Self.readRegularFileWithoutFollowingLinks(fileURL, maxBytes: maxSingleEntryBytes),
      let envelope = try? JSONDecoder().decode(DiskEnvelope.self, from: data),
      envelope.schemaVersion == DiskEnvelope.currentSchemaVersion,
      envelope.cacheKey == key,
      envelope.content.isStructurallyValid,
      !isExpired(content: envelope.content, storedAt: envelope.storedAt, at: currentNow)
    else {
      try? FileManager.default.removeItem(at: fileURL)
      return nil
    }

    let updatedEnvelope = DiskEnvelope(
      schemaVersion: envelope.schemaVersion,
      cacheKey: envelope.cacheKey,
      storedAt: envelope.storedAt,
      lastAccessedAt: currentNow,
      content: envelope.content
    )
    var promotedBytes = data.count
    if let updatedData = try? JSONEncoder().encode(updatedEnvelope),
      updatedData.count <= maxSingleEntryBytes,
      let dir = safeDirectoryURL()
    {
      if writeDiskDataAtomically(updatedData, to: fileURL, in: dir) {
        promotedBytes = updatedData.count
      }
    }

    setMemoryEntry(
      key: key,
      content: envelope.content,
      storedAt: envelope.storedAt,
      byteSize: promotedBytes
    )
    return envelope.content
  }

  func store(_ content: LyricsContent, for query: LyricsTrackQuery) {
    let key = query.cacheKey
    let currentNow = now()
    let envelope = DiskEnvelope(
      schemaVersion: DiskEnvelope.currentSchemaVersion,
      cacheKey: key,
      storedAt: currentNow,
      lastAccessedAt: currentNow,
      content: content
    )

    guard let data = try? JSONEncoder().encode(envelope),
      data.count <= maxSingleEntryBytes
    else {
      return
    }

    setMemoryEntry(
      key: key,
      content: content,
      storedAt: currentNow,
      byteSize: data.count
    )

    guard let dir = ensureSafeDirectory(),
      let fileURL = safeCacheFileURL(forKey: key)
    else {
      return
    }

    if maxDiskEntries == 0 || data.count > maxDiskBytes {
      removeDiskFile(forKey: key)
      return
    }

    guard !Self.isSymbolicLink(fileURL) else { return }
    if writeDiskDataAtomically(data, to: fileURL, in: dir) {
      evictDiskLRU(in: dir)
    }
  }

  func remove(for query: LyricsTrackQuery) {
    let key = query.cacheKey
    removeMemoryEntry(forKey: key)
    removeDiskFile(forKey: key)
  }

  func clear() {
    memoryEntries.removeAll()
    memoryBytes = 0

    guard let dir = safeDirectoryURL(),
      let names = try? FileManager.default.contentsOfDirectory(atPath: Self.nonTrailingPath(dir))
    else {
      return
    }
    for name in names where Self.isSafeCacheFileName(name) {
      let fileURL = dir.appending(path: name, directoryHint: .notDirectory)
      guard !Self.isSymbolicLink(fileURL) else { continue }
      try? FileManager.default.removeItem(at: fileURL)
    }
  }

  func stats() -> Stats {
    var diskCount = 0
    var diskBytes = 0

    if let dir = safeDirectoryURL(),
      let names = try? FileManager.default.contentsOfDirectory(atPath: Self.nonTrailingPath(dir))
    {
      for name in names where Self.isSafeCacheFileName(name) {
        let fileURL = dir.appending(path: name, directoryHint: .notDirectory)
        guard !Self.isSymbolicLink(fileURL),
          let size = Self.regularFileSize(fileURL)
        else {
          continue
        }
        diskCount += 1
        diskBytes += size
      }
    }

    return Stats(
      memoryCount: memoryEntries.count,
      memoryBytes: memoryBytes,
      diskCount: diskCount,
      diskBytes: diskBytes
    )
  }

  // MARK: Memory Helpers

  private func allocateSequence() -> UInt64 {
    nextSequence &+= 1
    return nextSequence
  }

  private func isExpired(content: LyricsContent, storedAt: Date, at date: Date) -> Bool {
    guard content == .notFound else { return false }
    return date.timeIntervalSince(storedAt) >= notFoundTTL
  }

  private func removeMemoryEntry(forKey key: String) {
    if let removed = memoryEntries.removeValue(forKey: key) {
      memoryBytes = max(0, memoryBytes - removed.byteSize)
    }
  }

  private func setMemoryEntry(
    key: String,
    content: LyricsContent,
    storedAt: Date,
    byteSize: Int
  ) {
    removeMemoryEntry(forKey: key)
    guard maxMemoryEntries > 0, byteSize <= maxMemoryBytes else {
      evictMemoryLRU()
      return
    }
    memoryEntries[key] = MemoryEntry(
      content: content,
      storedAt: storedAt,
      byteSize: byteSize,
      accessSequence: allocateSequence()
    )
    memoryBytes += byteSize
    evictMemoryLRU()
  }

  private func evictMemoryLRU() {
    while memoryEntries.count > maxMemoryEntries || memoryBytes > maxMemoryBytes {
      guard
        let oldest = memoryEntries.min(by: {
          $0.value.accessSequence < $1.value.accessSequence
        })
      else {
        break
      }
      removeMemoryEntry(forKey: oldest.key)
    }
  }

  // MARK: Disk Helpers

  private func safeDirectoryURL() -> URL? {
    guard let directory, !Self.isSymbolicLink(directory) else { return nil }
    return directory
  }

  private func ensureSafeDirectory() -> URL? {
    guard let directory, !Self.isSymbolicLink(directory) else { return nil }
    let path = Self.nonTrailingPath(directory)
    var isDir: ObjCBool = false
    if !FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
      do {
        try FileManager.default.createDirectory(
          at: directory,
          withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700]
        )
      } catch {
        return nil
      }
      guard !Self.isSymbolicLink(directory) else { return nil }
      return directory
    }
    guard isDir.boolValue else { return nil }
    var info = stat()
    guard lstat(path, &info) == 0,
      (info.st_mode & S_IFMT) == S_IFDIR,
      info.st_uid == getuid()
    else {
      return nil
    }
    if info.st_mode & 0o777 != 0o700 {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }
    return directory
  }

  private func safeCacheFileURL(forKey key: String) -> URL? {
    guard let dir = safeDirectoryURL() else { return nil }
    let fileName = Self.cacheFileName(for: key)
    guard Self.isSafeCacheFileName(fileName) else { return nil }
    return dir.appending(path: fileName, directoryHint: .notDirectory)
  }

  private func removeDiskFile(forKey key: String) {
    guard let fileURL = safeCacheFileURL(forKey: key),
      !Self.isSymbolicLink(fileURL)
    else {
      return
    }
    try? FileManager.default.removeItem(at: fileURL)
  }

  @discardableResult
  private func writeDiskDataAtomically(
    _ data: Data,
    to targetURL: URL,
    in directory: URL
  ) -> Bool {
    guard !Self.isSymbolicLink(directory), !Self.isSymbolicLink(targetURL) else {
      return false
    }
    let tempName = ".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp"
    let tempURL = directory.appending(path: tempName, directoryHint: .notDirectory)
    let tempPath = Self.nonTrailingPath(tempURL)
    let targetPath = Self.nonTrailingPath(targetURL)

    defer {
      try? FileManager.default.removeItem(at: tempURL)
    }

    guard
      FileManager.default.createFile(
        atPath: tempPath,
        contents: data,
        attributes: [.posixPermissions: 0o600]
      )
    else {
      return false
    }
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o600],
      ofItemAtPath: tempPath
    )

    guard !Self.isSymbolicLink(targetURL) else {
      return false
    }

    #if canImport(Darwin)
      return Darwin.rename(tempPath, targetPath) == 0
    #elseif canImport(Glibc)
      return Glibc.rename(tempPath, targetPath) == 0
    #else
      do {
        if FileManager.default.fileExists(atPath: targetPath) {
          try FileManager.default.removeItem(at: targetURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: targetURL)
        return true
      } catch {
        return false
      }
    #endif
  }

  private func evictDiskLRU(in directory: URL) {
    guard
      let names = try? FileManager.default.contentsOfDirectory(
        atPath: Self.nonTrailingPath(directory)
      )
    else {
      return
    }

    var files: [DiskFileInfo] = []
    var totalBytes = 0

    for name in names where Self.isSafeCacheFileName(name) {
      let fileURL = directory.appending(path: name, directoryHint: .notDirectory)
      guard !Self.isSymbolicLink(fileURL),
        let size = Self.regularFileSize(fileURL)
      else {
        continue
      }

      if size > maxSingleEntryBytes {
        try? FileManager.default.removeItem(at: fileURL)
        continue
      }

      guard
        let data = Self.readRegularFileWithoutFollowingLinks(
          fileURL, maxBytes: maxSingleEntryBytes),
        let envelope = try? JSONDecoder().decode(DiskEnvelope.self, from: data),
        envelope.schemaVersion == DiskEnvelope.currentSchemaVersion
      else {
        try? FileManager.default.removeItem(at: fileURL)
        continue
      }

      files.append(
        DiskFileInfo(
          url: fileURL,
          name: name,
          byteSize: size,
          lastAccessedAt: envelope.lastAccessedAt
        )
      )
      totalBytes += size
    }

    guard files.count > maxDiskEntries || totalBytes > maxDiskBytes else { return }

    files.sort {
      if $0.lastAccessedAt != $1.lastAccessedAt {
        return $0.lastAccessedAt < $1.lastAccessedAt
      }
      return $0.name < $1.name
    }

    var remainingCount = files.count
    for file in files {
      guard remainingCount > maxDiskEntries || totalBytes > maxDiskBytes else { break }
      guard !Self.isSymbolicLink(file.url) else { continue }
      if (try? FileManager.default.removeItem(at: file.url)) != nil {
        remainingCount -= 1
        totalBytes = max(0, totalBytes - file.byteSize)
      }
    }
  }

  private static func nonTrailingPath(_ url: URL) -> String {
    var path = url.path(percentEncoded: false)
    while path.count > 1 && path.hasSuffix("/") {
      path.removeLast()
    }
    return path
  }

  /// Fails closed: anything that cannot be inspected (other than a missing path) counts as a link.
  private static func isSymbolicLink(_ url: URL) -> Bool {
    var info = stat()
    if lstat(nonTrailingPath(url), &info) != 0 {
      return errno != ENOENT
    }
    return (info.st_mode & S_IFMT) == S_IFLNK
  }

  /// Opens with `O_NOFOLLOW` and validates the descriptor, so a path swapped for a link after an
  /// earlier check cannot be followed.
  private static func readRegularFileWithoutFollowingLinks(_ url: URL, maxBytes: Int) -> Data? {
    let descriptor = open(nonTrailingPath(url), O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0,
      (info.st_mode & S_IFMT) == S_IFREG,
      info.st_size >= 0,
      Int(info.st_size) <= maxBytes,
      let data = try? handle.read(upToCount: maxBytes + 1),
      data.count <= maxBytes
    else {
      return nil
    }
    return data
  }

  private static func regularFileSize(_ url: URL) -> Int? {
    let path = nonTrailingPath(url)
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let size = attributes[.size] as? NSNumber
    else {
      return nil
    }
    return size.intValue
  }
}

extension LyricsContent {
  /// Rejects tampered or corrupt cached content before it reaches the timeline or views.
  var isStructurallyValid: Bool {
    switch self {
    case .synced(let lyrics):
      guard !lyrics.lines.isEmpty, lyrics.lines.count <= LRCParser.maximumLines else {
        return false
      }
      var previous = 0.0
      for (index, line) in lyrics.lines.enumerated() {
        guard line.id == index,
          line.timestamp.isFinite,
          line.timestamp >= previous,
          line.timestamp <= 1_000_000,
          line.text.count <= LRCParser.maximumLineCharacters + 1
        else {
          return false
        }
        previous = line.timestamp
      }
      return true
    case .plain(let lines):
      return lines.count <= LRCParser.maximumLines
        && lines.allSatisfy { $0.count <= LRCParser.maximumLineCharacters + 1 }
    case .instrumental, .notFound:
      return true
    }
  }
}
