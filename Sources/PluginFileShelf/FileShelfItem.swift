import Foundation

/// A staged file or a pinned folder. Only a reference: the file itself is never copied or moved.
struct FileShelfItem: Identifiable, Hashable, Sendable {
  let url: URL
  /// `nil` until it has been read from disk.
  var status: FileStatus?

  /// Returns `nil` for anything but a file URL.
  init?(_ url: URL) {
    guard url.isFileURL else { return nil }
    self.url = url.standardizedFileURL
  }

  /// Equal for every spelling of the same path, such as "/a/../b" and "/b/".
  var id: String { url.path }
  var name: String { url.lastPathComponent }
  var isMissing: Bool { status == .missing }

  var isDirectory: Bool {
    status.map { $0 == .directory } ?? url.hasDirectoryPath
  }

  var isArchive: Bool {
    !isDirectory && url.pathExtension.lowercased() == "zip"
  }
}

/// What is currently on disk at a given location.
enum FileStatus: Hashable, Sendable {
  case file(byteCount: Int64)
  case directory
  case missing

  /// Reads all files off the main actor, because a network volume may take long to answer.
  @concurrent static func read(_ urls: [URL]) async -> [URL: FileStatus] {
    var statuses: [URL: FileStatus] = [:]
    for url in urls {
      guard !Task.isCancelled else { break }
      statuses[url] = FileStatus(of: url)
    }
    return statuses
  }

  private init(of url: URL) {
    let files = FileManager.default
    var isDirectory: ObjCBool = false
    // Follows symbolic links, so a link to a folder counts as a folder.
    if files.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
      self = .directory
    } else if let attributes = try? files.attributesOfItem(atPath: url.path) {
      self = .file(byteCount: (attributes[.size] as? NSNumber)?.int64Value ?? 0)
    } else {
      self = .missing
    }
  }
}
