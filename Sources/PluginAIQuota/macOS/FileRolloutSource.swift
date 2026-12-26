#if os(macOS)
  import Foundation

  /// Reads Codex session files below a folder the user chose, read-only.
  ///
  /// It opens only regular files named `rollout-*.jsonl`. Anything else in the folder, such as the
  /// `auth.json` that the Codex CLI keeps next to its sessions, is never opened. The folder itself
  /// may be a symbolic link (dotfile setups do that); entries inside it may not.
  struct FileRolloutSource: RolloutSource {
    /// Sessions live in `YYYY/MM/DD/`, so a few levels are enough.
    static let maximumDepth = 4
    static let maximumEntries = 2000
    /// A long session keeps writing to a file that was created days ago, so the newest files by
    /// name are compared by modification date.
    static let candidates = 20

    func recentTails(in directory: String, limit: Int) async throws -> [RolloutTail] {
      let manager = FileManager.default
      let root = URL(fileURLWithPath: directory, isDirectory: true).resolvingSymlinksInPath()
      let home = manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
      // A mistyped `/` or `~` would make every poll walk the user's whole disk.
      guard root.path != "/", root.path != home else {
        throw QuotaError.notConfigured("the Codex log folder (not your home folder)")
      }
      var isDirectory: ObjCBool = false
      guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue
      else { throw QuotaError.noData("The Codex log folder does not exist.") }

      var visited = 0
      var files: [URL] = []
      try collect(root, depth: 0, visited: &visited, files: &files, isRoot: true)
      try Task.checkCancellation()
      let dated = files.compactMap { url -> (URL, Date)? in
        guard
          let date = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        else { return nil }
        return (url, date)
      }
      .sorted { $0.1 > $1.1 }
      .prefix(limit)

      let tails = dated.compactMap { url, date in
        Self.tail(of: url).map { RolloutTail(text: $0, modifiedAt: date) }
      }
      guard !tails.isEmpty else {
        throw QuotaError.noData("No Codex session files found in that folder.")
      }
      return tails
    }

    /// Newest names first: files of this folder, then its subfolders.
    private func collect(
      _ directory: URL, depth: Int, visited: inout Int, files: inout [URL], isRoot: Bool
    ) throws {
      guard depth <= Self.maximumDepth, files.count < Self.candidates,
        visited < Self.maximumEntries
      else { return }
      let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
      let entries: [URL]
      do {
        entries = try FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
      } catch let error as CocoaError where error.code == .fileReadNoPermission {
        if isRoot { throw QuotaError.accessDenied }
        return
      } catch {
        if isRoot { throw QuotaError.noData("The Codex log folder could not be read.") }
        return
      }
      visited += entries.count
      let sorted = entries.sorted { $0.lastPathComponent > $1.lastPathComponent }
      var directories: [URL] = []
      for entry in sorted {
        guard let values = try? entry.resourceValues(forKeys: Set(keys)),
          values.isSymbolicLink != true
        else { continue }
        if values.isRegularFile == true {
          let name = entry.lastPathComponent
          if name.hasPrefix("rollout-"), entry.pathExtension == "jsonl" { files.append(entry) }
        } else if values.isDirectory == true {
          directories.append(entry)
        }
      }
      for child in directories {
        try Task.checkCancellation()
        try collect(child, depth: depth + 1, visited: &visited, files: &files, isRoot: false)
      }
    }

    /// The last `RolloutLimits.tailBytes` of the file, starting at a line boundary.
    static func tail(of url: URL) -> String? {
      guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
      defer { try? handle.close() }
      guard let size = try? handle.seekToEnd() else { return nil }
      let length = UInt64(RolloutLimits.tailBytes)
      let offset = size > length ? size - length : 0
      guard (try? handle.seek(toOffset: offset)) != nil,
        let data = try? handle.read(upToCount: RolloutLimits.tailBytes)
      else { return nil }
      let text = String(decoding: data, as: UTF8.self)
      guard offset > 0 else { return text }
      // The window starts in the middle of a line, which would not parse.
      guard let newline = text.firstIndex(of: "\n") else { return "" }
      return String(text[text.index(after: newline)...])
    }
  }
#endif
