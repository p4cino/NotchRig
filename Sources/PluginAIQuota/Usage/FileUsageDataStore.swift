import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Keeps one file of this plugin's own data in Application Support: the usage cache, or the
/// downloaded prices. It writes only there, readable by the user alone from the first byte, and it
/// never follows a symbolic link for the file.
struct FileUsageDataStore: UsageDataStore {
  /// A file larger than this is not read back: it was not written by this plugin.
  let maximumLoadBytes: Int
  private let directory: URL
  private let url: URL

  init(directory: URL = Self.defaultDirectory(), name: String, maximumLoadBytes: Int) {
    self.directory = directory
    url = directory.appending(path: name, directoryHint: .notDirectory)
    self.maximumLoadBytes = maximumLoadBytes
  }

  static func defaultDirectory() -> URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return
      base
      .appending(path: "NotchHub", directoryHint: .isDirectory)
      .appending(path: "PluginAIQuota", directoryHint: .isDirectory)
  }

  /// Opened with `O_NOFOLLOW` and read for at most one byte more than the limit, so a file that was
  /// swapped for a link or a huge file after any earlier check is still not followed or slurped.
  func load() -> Data? {
    // `O_NONBLOCK`: a FIFO put in place of the file must not block the caller on `open`.
    let descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
      info.st_size <= maximumLoadBytes
    else { return nil }
    guard let data = try? handle.read(upToCount: maximumLoadBytes + 1),
      data.count <= maximumLoadBytes
    else { return nil }
    return data
  }

  /// Written to a new file that is created `0600` and then renamed over the old one, so the data is
  /// never readable by others and a reader never sees half of it.
  @discardableResult
  func save(_ data: Data) -> Bool {
    guard data.count <= maximumLoadBytes, !isSymbolicLink(directory), !isSymbolicLink(url) else {
      return false
    }
    let manager = FileManager.default
    do {
      try manager.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      // A folder that already existed may have been made with looser rights.
      try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    } catch {
      return false
    }
    let temporary = directory.appending(
      path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp", directoryHint: .notDirectory)
    let descriptor = open(
      temporary.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { return false }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    do {
      try handle.write(contentsOf: data)
      try handle.close()
    } catch {
      unlink(temporary.path(percentEncoded: false))
      return false
    }
    // Statistics are a convenience: a full disk must not become an error on screen.
    guard rename(temporary.path(percentEncoded: false), url.path(percentEncoded: false)) == 0
    else {
      unlink(temporary.path(percentEncoded: false))
      return false
    }
    return true
  }

  func remove() {
    guard !isSymbolicLink(url) else { return }
    try? FileManager.default.removeItem(at: url)
  }

  private func isSymbolicLink(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
  }
}
