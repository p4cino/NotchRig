#if canImport(Darwin)
  import Darwin
  import Foundation

  /// The mark macOS puts on downloaded files so that Gatekeeper checks them before they run.
  enum Quarantine {
    private static let attribute = "com.apple.quarantine"

    /// `unzip` does not pass the mark on, so without this an app from a downloaded archive would
    /// escape Gatekeeper.
    static func copy(from archive: URL, toTreeAt root: URL) throws {
      guard let mark = value(of: archive.resolvingSymlinksInPath()) ?? value(of: archive) else {
        return
      }
      try apply(mark, toTreeAt: root)
    }

    private static func apply(_ mark: [UInt8], toTreeAt item: URL) throws {
      try set(mark, on: item)
      let type =
        try FileManager.default.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType
      guard type == .typeDirectory else { return }
      for name in try FileManager.default.contentsOfDirectory(atPath: item.path) {
        try apply(mark, toTreeAt: item.appending(component: name))
      }
    }

    static func value(of file: URL) -> [UInt8]? {
      let size = getxattr(file.path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
      guard size > 0 else { return nil }
      var value = [UInt8](repeating: 0, count: size)
      let count = getxattr(file.path, attribute, &value, size, 0, XATTR_NOFOLLOW)
      return count == size ? value : nil
    }

    static func set(_ mark: [UInt8], on file: URL) throws {
      let path = file.path
      if setxattr(path, attribute, mark, mark.count, 0, XATTR_NOFOLLOW) == 0 { return }
      let error = errno
      // Read-only files refuse new attributes until they are writable.
      var status = stat()
      guard error == EACCES, lstat(path, &status) == 0 else { throw posixError(error) }
      let mode = status.st_mode & 0o7777
      guard lchmod(path, mode | S_IWUSR) == 0 else { throw posixError(errno) }
      defer { _ = lchmod(path, mode) }
      guard setxattr(path, attribute, mark, mark.count, 0, XATTR_NOFOLLOW) == 0 else {
        throw posixError(errno)
      }
    }

    private static func posixError(_ code: Int32) -> POSIXError {
      POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
  }
#endif
