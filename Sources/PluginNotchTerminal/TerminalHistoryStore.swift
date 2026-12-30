import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A saved command entry in persistent history.
struct TerminalHistoryEntry: Codable, Identifiable, Equatable, Sendable {
  static let maximumPreviewBytes = 4_096

  var id: UUID
  var command: String
  var workingDirectory: String
  var usedShellMode: Bool
  var startedAt: Date
  var durationSeconds: Double
  var exitCode: Int32
  var wasCancelled: Bool
  var timedOut: Bool
  var wasTruncated: Bool
  /// Optional bounded output snippet persisted only when `saveOutputInHistory` is enabled.
  var outputPreview: String?

  init(
    id: UUID,
    command: String,
    workingDirectory: String,
    usedShellMode: Bool,
    startedAt: Date,
    durationSeconds: Double,
    exitCode: Int32,
    wasCancelled: Bool,
    timedOut: Bool,
    wasTruncated: Bool,
    outputPreview: String? = nil
  ) {
    self.id = id
    self.command = command
    self.workingDirectory = workingDirectory
    self.usedShellMode = usedShellMode
    self.startedAt = startedAt
    self.durationSeconds = durationSeconds
    self.exitCode = exitCode
    self.wasCancelled = wasCancelled
    self.timedOut = timedOut
    self.wasTruncated = wasTruncated
    self.outputPreview = outputPreview.map {
      TerminalOutputSanitizer.truncateUTF8($0, maxBytes: Self.maximumPreviewBytes)
    }
  }
}

/// A pinned command that remembers which execution mode it was authored for.
struct TerminalPinnedCommand: Codable, Identifiable, Equatable, Sendable {
  var id: UUID
  var command: String
  var usedShellMode: Bool

  init(id: UUID = UUID(), command: String, usedShellMode: Bool) {
    self.id = id
    self.command = command
    self.usedShellMode = usedShellMode
  }
}

struct TerminalHistoryLoad: Equatable, Sendable {
  var entries: [TerminalHistoryEntry]
  var recoveredFromDamage = false
}

/// Persists bounded command history locally. Tests replace this with an in-memory store.
@MainActor
protocol TerminalHistoryStore: AnyObject {
  func load() -> TerminalHistoryLoad
  func save(_ entries: [TerminalHistoryEntry]) throws
}

/// JSON file store in `~/Library/Application Support/NotchRig/PluginNotchTerminal`.
/// Enforces `0700` directory, `0600` file, `O_NOFOLLOW` temp write, `fchmod`, `fsync`, atomic
/// `rename`, and refuses symlinks.
@MainActor
final class FileTerminalHistoryStore: TerminalHistoryStore {
  enum StorageError: Error, Equatable {
    case symbolicLink
    case insecureDirectoryOwnership
    case newerVersion
    case ioFailure
  }

  static let fileName = "history.json"
  static let corruptFileName = "history.corrupt.json"
  static let currentVersion = 1
  static let maximumEntries = 50

  private struct Envelope: Codable {
    var version: Int
    var entries: [TerminalHistoryEntry]
  }

  let directory: URL
  private let fileManager: FileManager

  init(
    directory: URL = FileTerminalHistoryStore.defaultDirectory(),
    fileManager: FileManager = .default
  ) {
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
      .appending(path: "PluginNotchTerminal", directoryHint: .isDirectory)
  }

  private var fileURL: URL {
    directory.appending(path: Self.fileName, directoryHint: .notDirectory)
  }

  func load() -> TerminalHistoryLoad {
    guard !Self.isSymbolicLink(directory.path), !Self.isSymbolicLink(fileURL.path) else {
      return TerminalHistoryLoad(entries: [])
    }
    guard let fd = Self.openReadOnlyNoFollow(fileURL.path) else {
      return TerminalHistoryLoad(entries: [])
    }
    let data = Self.readAllAndClose(fd)
    guard !data.isEmpty else {
      setAsideCorruptFile()
      return TerminalHistoryLoad(entries: [], recoveredFromDamage: true)
    }
    do {
      let envelope = try Self.decoder.decode(Envelope.self, from: data)
      guard envelope.version <= Self.currentVersion else { throw StorageError.newerVersion }
      let bounded = Array(envelope.entries.prefix(Self.maximumEntries))
      return TerminalHistoryLoad(entries: bounded)
    } catch {
      setAsideCorruptFile()
      return TerminalHistoryLoad(entries: [], recoveredFromDamage: true)
    }
  }

  func save(_ entries: [TerminalHistoryEntry]) throws {
    guard !Self.isSymbolicLink(directory.path), !Self.isSymbolicLink(fileURL.path) else {
      throw StorageError.symbolicLink
    }
    try ensureSecureDirectory()
    let bounded = Array(entries.prefix(Self.maximumEntries))
    let envelope = Envelope(version: Self.currentVersion, entries: bounded)
    let data = try Self.encoder.encode(envelope)
    try writeAtomically(data, to: fileURL.path)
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

  private func ensureSecureDirectory() throws {
    var st = stat()
    let exists = directory.path.withCString { lstat($0, &st) == 0 }
    if exists {
      if (st.st_mode & S_IFMT) == S_IFLNK {
        throw StorageError.symbolicLink
      }
      guard (st.st_mode & S_IFMT) == S_IFDIR else {
        throw StorageError.ioFailure
      }
      guard st.st_uid == getuid() else {
        throw StorageError.insecureDirectoryOwnership
      }
      if (st.st_mode & 0o777) != 0o700 {
        guard directory.path.withCString({ chmod($0, 0o700) == 0 }) else {
          throw StorageError.ioFailure
        }
      }
      return
    }

    try fileManager.createDirectory(
      at: directory,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    // Verify the created leaf is not a symlink and has strict permissions.
    guard !Self.isSymbolicLink(directory.path) else { throw StorageError.symbolicLink }
    guard directory.path.withCString({ chmod($0, 0o700) == 0 }) else {
      throw StorageError.ioFailure
    }
  }

  private func writeAtomically(_ data: Data, to path: String) throws {
    let tempURL = directory.appending(
      path: ".\(Self.fileName).\(UUID().uuidString).tmp", directoryHint: .notDirectory)
    let tempPath = tempURL.path

    let fd = tempPath.withCString { cPath in
      open(cPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    }
    guard fd >= 0 else {
      throw StorageError.ioFailure
    }

    var wroteSuccessfully = false
    defer {
      close(fd)
      if !wroteSuccessfully {
        _ = tempPath.withCString { unlink($0) }
      }
    }

    // Set 0600 explicitly regardless of process umask before writing any bytes.
    guard fchmod(fd, 0o600) == 0 else {
      throw StorageError.ioFailure
    }

    try data.withUnsafeBytes { rawBuffer in
      guard let base = rawBuffer.baseAddress else { return }
      var written = 0
      while written < rawBuffer.count {
        let count = write(fd, base.advanced(by: written), rawBuffer.count - written)
        if count < 0 {
          if errno == EINTR { continue }
          throw StorageError.ioFailure
        }
        written += count
      }
    }

    guard fsync(fd) == 0 else {
      throw StorageError.ioFailure
    }

    // Re-check target isn't a symlink immediately before replacing.
    guard !Self.isSymbolicLink(path) else {
      throw StorageError.symbolicLink
    }

    let renamed = tempPath.withCString { src in
      path.withCString { dst in
        rename(src, dst)
      }
    }
    guard renamed == 0 else {
      throw StorageError.ioFailure
    }
    wroteSuccessfully = true
  }

  private func setAsideCorruptFile() {
    let corruptPath = directory.appending(
      path: Self.corruptFileName, directoryHint: .notDirectory
    ).path
    guard !Self.isSymbolicLink(fileURL.path), !Self.isSymbolicLink(corruptPath) else { return }
    let moved = fileURL.path.withCString { src in
      corruptPath.withCString { dst in
        rename(src, dst)
      }
    }
    if moved == 0 {
      _ = corruptPath.withCString { chmod($0, 0o600) }
    }
  }

  private static func isSymbolicLink(_ path: String) -> Bool {
    var st = stat()
    guard path.withCString({ lstat($0, &st) == 0 }) else { return false }
    return (st.st_mode & S_IFMT) == S_IFLNK
  }

  private static func openReadOnlyNoFollow(_ path: String) -> Int32? {
    let fd = path.withCString { open($0, O_RDONLY | O_NOFOLLOW) }
    guard fd >= 0 else { return nil }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
      close(fd)
      return nil
    }
    return fd
  }

  private static func readAllAndClose(_ fd: Int32) -> Data {
    defer { close(fd) }
    // Guard against unexpectedly huge files (> 2 MiB) so load stays bounded.
    let maxBytes = 2 * 1024 * 1024
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    while data.count <= maxBytes {
      let count = buffer.withUnsafeMutableBytes { raw in
        read(fd, raw.baseAddress, raw.count)
      }
      if count < 0 {
        if errno == EINTR { continue }
        return Data()
      }
      if count == 0 { break }
      data.append(contentsOf: buffer[..<count])
    }
    return data.count <= maxBytes ? data : Data()
  }
}
