import Foundation

/// Reads a folder's entries from disk. Plain Foundation, so tests run it against a temporary folder.
///
/// It never opens a file's contents. The one exception is the `Info.plist` of a Safari `.download`
/// bundle, from which exactly two numbers are taken; the rest of it (which includes the source URL)
/// is dropped at once.
struct DiskDownloadsReader: Sendable {
  /// Plist keys that Safari writes into a `.download` bundle.
  static let expectedSizeKey = "DownloadEntryProgressTotalToLoad"
  static let receivedSizeKey = "DownloadEntryProgressBytesSoFar"
  static let infoPlistName = "Info.plist"
  /// A bigger plist is not Safari's; it is not read.
  static let maxPlistBytes = 1_000_000

  let url: URL

  /// The Downloads folder of the current user. Resolving the path does no I/O and asks for nothing.
  static func downloadsFolder() -> URL {
    FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
      ?? URL(filePath: NSHomeDirectory()).appending(path: "Downloads", directoryHint: .isDirectory)
  }

  /// Lists the folder, or reads only `names`. Throws `DownloadsFolderError`.
  func read(only names: [String]?) throws -> [FolderEntry] {
    let listed: [String]
    if let names {
      listed = names
    } else {
      do {
        listed = try FileManager.default.contentsOfDirectory(
          atPath: url.path(percentEncoded: false))
      } catch {
        throw Self.classify(error)
      }
    }
    return listed.compactMap { name in
      name.hasPrefix(".") ? nil : entry(named: name)
    }
  }

  /// The first access: does the same listing, and reports instead of throwing.
  func requestAccess() -> DownloadsFolderStatus {
    do {
      _ = try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))
      return .granted
    } catch {
      return Self.classify(error) == .missing ? .missing : .denied
    }
  }

  func exists(_ name: String) -> Bool {
    FileManager.default.fileExists(atPath: url.appending(path: name).path(percentEncoded: false))
  }

  // MARK: Entries

  /// `nil` when the entry vanished between the listing and now, which browsers do all the time.
  private func entry(named name: String) -> FolderEntry? {
    let location = url.appending(path: name)
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
    guard let values = try? location.resourceValues(forKeys: keys) else { return nil }
    let isDirectory = values.isDirectory ?? false
    var entry = FolderEntry(
      name: name, isDirectory: isDirectory, size: values.fileSize.map(Int64.init),
      modified: values.contentModificationDate)
    if isDirectory, PartialName(fileName: name)?.kind == .safari {
      applyBundle(at: location, to: &entry)
    }
    return entry
  }

  /// A Safari `.download` bundle: the data file inside grows, and `Info.plist` knows the total.
  private func applyBundle(at bundle: URL, to entry: inout FolderEntry) {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
    let children =
      (try? FileManager.default.contentsOfDirectory(
        at: bundle, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
    var largest: (size: Int64, modified: Date?)?
    for child in children where child.lastPathComponent != Self.infoPlistName {
      guard let values = try? child.resourceValues(forKeys: keys), values.isRegularFile == true,
        let size = values.fileSize.map(Int64.init)
      else { continue }
      if largest == nil || size > largest?.size ?? 0 {
        largest = (size, values.contentModificationDate)
      }
    }
    let plist = Self.plistNumbers(in: bundle.appending(path: Self.infoPlistName))
    // The data file is fresher than the plist, which Safari updates lazily.
    var received = largest?.size ?? plist.received ?? 0
    if let expected = plist.expected, expected > 0 {
      received = min(received, expected)
    }
    entry.size = received
    entry.expectedSize = plist.expected
    // The bundle's own date does not change while its content grows.
    entry.modified = largest?.modified ?? entry.modified
  }

  private static func plistNumbers(in file: URL) -> (expected: Int64?, received: Int64?) {
    guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size <= maxPlistBytes, let data = try? Data(contentsOf: file),
      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
      let dictionary = plist as? [String: Any]
    else { return (nil, nil) }
    return (number(dictionary[expectedSizeKey]), number(dictionary[receivedSizeKey]))
  }

  private static func number(_ value: Any?) -> Int64? {
    switch value {
    case let value as Int64: value
    case let value as Int: Int64(value)
    case let value as NSNumber: value.int64Value
    default: nil
    }
  }

  // MARK: Errors

  /// Only a refusal by macOS counts as "denied". Anything else is temporary or a missing folder.
  static func classify(_ error: any Error) -> DownloadsFolderError {
    let nsError = error as NSError
    let chain = [nsError] + [nsError.userInfo[NSUnderlyingErrorKey] as? NSError].compactMap { $0 }
    for item in chain {
      switch (item.domain, item.code) {
      case (NSPOSIXErrorDomain, Int(EPERM)), (NSPOSIXErrorDomain, Int(EACCES)),
        (NSCocoaErrorDomain, NSFileReadNoPermissionError):
        return .accessDenied
      case (NSPOSIXErrorDomain, Int(ENOENT)), (NSCocoaErrorDomain, NSFileReadNoSuchFileError),
        (NSCocoaErrorDomain, NSFileNoSuchFileError):
        return .missing
      default:
        continue
      }
    }
    return .failed
  }
}
