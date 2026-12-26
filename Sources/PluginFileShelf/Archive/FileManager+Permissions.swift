import Foundation

/// Archives may contain read-only folders, which cannot be moved, emptied or deleted as they are.
extension FileManager {
  func permissions(of file: URL) throws -> Int {
    (try attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o755
  }

  func setPermissions(_ permissions: Int, of file: URL) throws {
    try setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
  }

  /// Deletes a folder that this app created, whatever the permissions inside it.
  func discard(_ folder: URL) {
    if (try? removeItem(at: folder)) == nil {
      try? makeFoldersWritable(in: folder)
      try? removeItem(at: folder)
    }
  }

  /// Unlocks each folder before listing it. An enumerator would skip a folder it cannot read.
  func makeFoldersWritable(in folder: URL) throws {
    // Symbolic links are not followed and do not count as folders.
    let type = try attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType
    guard type == .typeDirectory else { return }
    try setPermissions(0o700, of: folder)
    for name in try contentsOfDirectory(atPath: folder.path) {
      try makeFoldersWritable(in: folder.appending(component: name))
    }
  }
}
