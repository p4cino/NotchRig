import Foundation
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Cross-platform POSIX-hardened per-session output directory (`0700`) with symlink refusal.
///
/// The session directory is created lazily on the first conversion output allocation and deleted
/// synchronously on `cleanup()`. Once closed, it refuses to recreate the directory so late
/// background tasks cannot write stray files after `stop()`.
public final class LocalOutputWorkspace: OutputWorkspace, Sendable {
  private struct State: Sendable {
    var sessionDirectory: URL?
    var reservedNames: Set<String> = []
    var isClosed = false
  }

  private let baseDirectory: URL
  private let sessionPrefix: String
  private let state = Mutex(State())

  public init(
    baseDirectory: URL = FileManager.default.temporaryDirectory,
    sessionPrefix: String = "notchrig-converter-"
  ) {
    self.baseDirectory = baseDirectory
    self.sessionPrefix = sessionPrefix
  }

  deinit {
    cleanup()
  }

  /// Exposed strictly for tests and diagnostics to inspect the active session folder.
  var currentSessionDirectory: URL? {
    state.withLock { $0.sessionDirectory }
  }

  public func validateRegularInput(_ url: URL) throws -> Int64 {
    let path = url.path
    let name = url.lastPathComponent
    guard !path.isEmpty, !path.utf8.contains(0) else {
      throw ConversionError.notARegularFile(name)
    }

    var info = stat()
    guard lstat(path, &info) == 0 else {
      throw ConversionError.notARegularFile(name)
    }

    let fileType = info.st_mode & S_IFMT
    if fileType == S_IFLNK {
      throw ConversionError.symlinkRefused(name)
    }
    guard fileType == S_IFREG else {
      throw ConversionError.notARegularFile(name)
    }

    // Re-check with O_NOFOLLOW + fstat to close the TOCTOU gap for symlinks/special files.
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else {
      if errno == ELOOP {
        throw ConversionError.symlinkRefused(name)
      }
      throw ConversionError.notARegularFile(name)
    }
    defer { close(fd) }

    var fdInfo = stat()
    guard fstat(fd, &fdInfo) == 0, (fdInfo.st_mode & S_IFMT) == S_IFREG else {
      throw ConversionError.notARegularFile(name)
    }

    return Int64(fdInfo.st_size)
  }

  public func allocateOutputURL(for inputName: String, target: ConverterOutputFormat) throws -> URL
  {
    let baseName = ConversionPlanner.outputFileName(for: inputName, target: target)
    return try state.withLock { state in
      guard !state.isClosed else {
        throw ConversionError.workspaceClosed
      }
      let dir = try ensureSessionDirectory(in: &state)
      let uniqueName = firstFreeName(for: baseName, in: dir, reserved: &state.reservedNames)
      return dir.appending(component: uniqueName, directoryHint: .notDirectory)
    }
  }

  public func readRegularFileData(at url: URL, maxBytes: Int) throws -> Data {
    let path = url.path
    let name = url.lastPathComponent
    guard !path.isEmpty, !path.utf8.contains(0) else {
      throw ConversionError.notARegularFile(name)
    }

    // `O_NONBLOCK` matches `validateRegularInput`: without it, a file swapped for a FIFO between
    // the check and this open blocks the open forever, and a blocked `open` cannot be cancelled.
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else {
      if errno == ELOOP {
        throw ConversionError.symlinkRefused(name)
      }
      throw ConversionError.notARegularFile(name)
    }
    defer { close(fd) }

    var info = stat()
    guard fstat(fd, &info) == 0 else {
      throw ConversionError.notARegularFile(name)
    }
    let fileType = info.st_mode & S_IFMT
    if fileType == S_IFLNK {
      throw ConversionError.symlinkRefused(name)
    }
    guard fileType == S_IFREG else {
      throw ConversionError.notARegularFile(name)
    }
    if info.st_size > Int64(maxBytes) {
      throw ConversionError.fileTooLarge(name: name, maxBytes: maxBytes)
    }

    var data = Data()
    let expected = max(0, min(Int(info.st_size), maxBytes))
    data.reserveCapacity(expected)

    let chunkSize = 64 * 1024
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    while true {
      let count = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return read(fd, base, raw.count)
      }
      if count < 0 {
        if errno == EINTR { continue }
        throw ConversionError.conversionFailed(L10n.format("Failed to read “%@”.", name))
      }
      if count == 0 { break }
      if data.count + count > maxBytes {
        throw ConversionError.fileTooLarge(name: name, maxBytes: maxBytes)
      }
      data.append(contentsOf: buffer[0..<count])
    }
    return data
  }

  public func writeNewOutputFile(_ data: Data, to outputURL: URL) throws {
    guard isStrictlyInsideActiveSession(outputURL) else {
      throw ConversionError.invalidOutputPath
    }
    let path = outputURL.path
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      if errno == ELOOP {
        throw ConversionError.symlinkRefused(outputURL.lastPathComponent)
      }
      throw ConversionError.conversionFailed(
        L10n.format("Failed to create output file “%@”.", outputURL.lastPathComponent))
    }

    var writeSucceeded = false
    defer {
      close(fd)
      if !writeSucceeded {
        unlink(path)
      }
    }

    try data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var offset = 0
      while offset < raw.count {
        let written = write(fd, base.advanced(by: offset), raw.count - offset)
        if written < 0 {
          if errno == EINTR { continue }
          throw ConversionError.conversionFailed(
            L10n.format("Failed to write output file “%@”.", outputURL.lastPathComponent))
        }
        offset += written
      }
    }
    writeSucceeded = true
  }

  public func isValidOutput(_ url: URL) -> Bool {
    guard isStrictlyInsideActiveSession(url) else { return false }
    return regularFileSize(atPath: url.path) != nil
  }

  public func outputByteCount(for url: URL) -> Int64? {
    guard isStrictlyInsideActiveSession(url) else { return nil }
    return regularFileSize(atPath: url.path)
  }

  public func removeOutput(at url: URL) {
    guard isStrictlyInsideActiveSession(url) else { return }
    let path = url.path
    var info = stat()
    guard lstat(path, &info) == 0 else { return }
    let fileType = info.st_mode & S_IFMT
    if fileType == S_IFREG || fileType == S_IFLNK {
      unlink(path)
    }
    state.withLock { state in
      _ = state.reservedNames.remove(url.lastPathComponent.lowercased())
    }
  }

  public func clearContents() {
    let dir: URL? = state.withLock { state in
      state.reservedNames.removeAll()
      return state.sessionDirectory
    }
    guard let dir else { return }
    removeChildrenSafely(in: dir)
  }

  public func cleanup() {
    let dir: URL? = state.withLock { state in
      state.isClosed = true
      state.reservedNames.removeAll()
      let current = state.sessionDirectory
      state.sessionDirectory = nil
      return current
    }
    guard let dir else { return }
    removeDirectoryTreeSafely(at: dir)
  }

  // MARK: Private helpers

  private func ensureSessionDirectory(in state: inout State) throws -> URL {
    if let existing = state.sessionDirectory {
      if isOwnedRealDirectory(atPath: existing.path) {
        return existing
      }
      throw ConversionError.conversionFailed(
        L10n.string("The private output folder is no longer valid."))
    }

    let name = sessionPrefix + UUID().uuidString.lowercased()
    let dir = baseDirectory.appending(component: name, directoryHint: .isDirectory)
    if mkdir(dir.path, 0o700) != 0 {
      throw ConversionError.conversionFailed(
        L10n.string("Could not create a private output folder."))
    }
    guard isOwnedRealDirectory(atPath: dir.path) else {
      unlink(dir.path)
      throw ConversionError.conversionFailed(
        L10n.string("Could not verify the private output folder."))
    }
    state.sessionDirectory = dir
    return dir
  }

  private func isOwnedRealDirectory(atPath path: String) -> Bool {
    var info = stat()
    guard lstat(path, &info) == 0 else { return false }
    guard (info.st_mode & S_IFMT) == S_IFDIR else { return false }
    return info.st_uid == getuid()
  }

  private func isStrictlyInsideActiveSession(_ url: URL) -> Bool {
    let dir: URL? = state.withLock { state in
      guard !state.isClosed else { return nil }
      return state.sessionDirectory
    }
    guard let dir, isOwnedRealDirectory(atPath: dir.path) else { return false }

    let candidatePath = url.standardizedFileURL.path
    let sessionPath = dir.standardizedFileURL.path
    guard !candidatePath.utf8.contains(0) else { return false }

    let prefix = sessionPath.hasSuffix("/") ? sessionPath : sessionPath + "/"
    guard candidatePath.hasPrefix(prefix), candidatePath.count > prefix.count else {
      return false
    }
    // Reject nested traversal segments.
    let relative = candidatePath.dropFirst(prefix.count)
    return !relative.split(separator: "/").contains("..")
  }

  private func regularFileSize(atPath path: String) -> Int64? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    guard (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    return Int64(info.st_size)
  }

  private func firstFreeName(for baseName: String, in dir: URL, reserved: inout Set<String>)
    -> String
  {
    var number = 1
    while true {
      let candidate = numbered(baseName, number)
      let candidateKey = candidate.lowercased()
      let candidateURL = dir.appending(component: candidate, directoryHint: .notDirectory)
      var info = stat()
      let existsOnDisk = lstat(candidateURL.path, &info) == 0
      if !reserved.contains(candidateKey) && !existsOnDisk {
        reserved.insert(candidateKey)
        return candidate
      }
      number += 1
    }
  }

  private func numbered(_ name: String, _ number: Int) -> String {
    guard number > 1 else { return name }
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
      return "\(name) \(number)"
    }
    return "\(name[..<dot]) \(number)\(name[dot...])"
  }

  private func removeChildrenSafely(in dir: URL) {
    guard isOwnedRealDirectory(atPath: dir.path) else { return }
    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
      return
    }
    for entry in entries where entry != "." && entry != ".." {
      let child = dir.appending(component: entry)
      removeEntrySafely(atPath: child.path)
    }
  }

  private func removeDirectoryTreeSafely(at dir: URL) {
    var info = stat()
    guard lstat(dir.path, &info) == 0 else { return }
    let fileType = info.st_mode & S_IFMT
    if fileType == S_IFLNK {
      // Never recurse into a symlinked session directory.
      unlink(dir.path)
      return
    }
    guard fileType == S_IFDIR, info.st_uid == getuid() else { return }
    removeChildrenSafely(in: dir)
    rmdir(dir.path)
  }

  private func removeEntrySafely(atPath path: String) {
    var info = stat()
    guard lstat(path, &info) == 0 else { return }
    if (info.st_mode & S_IFMT) == S_IFDIR {
      if let entries = try? FileManager.default.contentsOfDirectory(atPath: path) {
        for entry in entries where entry != "." && entry != ".." {
          removeEntrySafely(atPath: (path as NSString).appendingPathComponent(entry))
        }
      }
      rmdir(path)
    } else {
      unlink(path)
    }
  }
}
