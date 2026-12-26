import Foundation

/// Finds names that do not collide with existing files, in Finder's style: "Archive 2.zip".
enum FileNaming {
  /// Names with equal keys cannot coexist in one folder on a default macOS volume.
  static func collisionKey(_ name: String) -> String {
    name.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
  }

  static func firstFreeName(for name: String, isFree: (String) throws -> Bool) rethrows -> String {
    var number = 1
    while true {
      let candidate = numbered(name, number)
      if try isFree(candidate) {
        return candidate
      }
      number += 1
    }
  }

  /// Moves `item` to the first free name in `folder` and never replaces anything.
  static func move(_ item: URL, into folder: URL, as name: String) throws -> URL {
    var target = item
    _ = try firstFreeName(for: name) { candidate in
      try Task.checkCancellation()
      target = folder.appending(component: candidate)
      do {
        try FileManager.default.moveItem(at: item, to: target)
        return true
      } catch CocoaError.fileWriteFileExists {
        return false
      }
    }
    return target
  }

  private static func numbered(_ name: String, _ number: Int) -> String {
    guard number > 1 else { return name }
    let path = name as NSString
    let stem = "\(path.deletingPathExtension) \(number)"
    return path.pathExtension.isEmpty ? stem : "\(stem).\(path.pathExtension)"
  }
}
