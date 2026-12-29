import Foundation

/// Drives the `zip` and `unzip` tools that ship with macOS.
///
/// Everything happens in a private folder on the destination's volume. Only a finished and verified
/// result is moved to the user's folder, so a failure or a cancellation leaves nothing behind.
struct ZipArchiveService: ArchiveService {
  /// Keeps an argument list well below the system's limit of 1 MB.
  private static let itemsPerInvocation = 500
  /// Resource forks that Finder adds to its archives. Without Finder they are only clutter.
  private static let resourceForkFolder = "__MACOSX"

  @concurrent func zip(_ items: [URL], into folder: URL) async throws -> URL {
    guard let first = items.first else { throw ArchiveError.nothingToArchive }
    let name = items.count == 1 ? Self.safeName(first.lastPathComponent) : "Archive"
    return try await withWorkspace(near: folder) { workspace in
      let archive = workspace.appending(component: "archive.zip")
      for batch in try batches(of: items, in: workspace) {
        // The leading "./" keeps a file called "-rf" from being read as an option.
        let names = batch.names.map { "./\($0)" }
        try await run(
          "/usr/bin/zip", ["-q", "-r", "-y", "-X", archive.path, "--"] + names, in: batch.folder)
      }
      return try FileNaming.move(archive, into: folder, as: "\(name).zip")
    }
  }

  @concurrent func unzip(_ archive: URL) async throws -> URL {
    let folder = archive.deletingLastPathComponent()
    return try await withWorkspace(near: folder) { workspace in
      // Copy the archive into the workspace and validate and extract that one file. Listing the
      // original and then extracting it through a symlink let the bytes that were checked differ
      // from the bytes that were extracted: a Downloads folder is exactly where an archive can be
      // swapped between the two reads.
      let staged = workspace.appending(component: "archive.zip")
      try FileManager.default.copyItem(at: archive, to: staged)
      let entries = try ZipListing(contentsOf: staged).entries
      guard !entries.isEmpty else { throw ArchiveError.empty }
      try ExtractionPolicy.validate(entries)
      // `unzip` expands wildcards in the archive's name, so give it a name without any.
      // Status 1 means that everything was extracted, but with warnings. Archives from Windows
      // that separate folders with backslashes cause one.
      try await run(
        "/usr/bin/unzip", ["-q", "-o", "archive.zip", "-d", "contents"], in: workspace,
        acceptedStatuses: [0, 1])

      let contents = workspace.appending(component: "contents", directoryHint: .isDirectory)
      let resourceForks = contents.appending(component: Self.resourceForkFolder)
      if (try? FileManager.default.attributesOfItem(atPath: resourceForks.path)) != nil {
        FileManager.default.discard(resourceForks)
      }
      let names = try FileManager.default.contentsOfDirectory(atPath: contents.path)
      guard !names.isEmpty else { throw ArchiveError.empty }
      let isSingleItem = names.count == 1
      let result = isSingleItem ? contents.appending(component: names[0]) : contents
      try ExtractionPolicy.validateLinks(in: result)
      #if canImport(Darwin)
        try Quarantine.copy(from: archive, toTreeAt: result)
      #endif
      let name =
        isSingleItem ? names[0] : Self.safeName(Self.archiveStem(of: archive.lastPathComponent))
      let permissions = try FileManager.default.permissions(of: result)
      try FileManager.default.setPermissions(permissions | 0o200, of: result)
      let destination = try FileNaming.move(result, into: folder, as: name)
      try FileManager.default.setPermissions(permissions, of: destination)
      return destination
    }
  }

  // MARK: Batches

  private struct Batch {
    let folder: URL
    let names: [String]
  }

  /// Groups the items by parent folder, because `zip` stores paths relative to where it runs.
  ///
  /// Items from different folders may share a name. Those are copied under a free name first, which
  /// takes no extra space on APFS.
  private func batches(of items: [URL], in workspace: URL) throws -> [Batch] {
    let copies = workspace.appending(component: "renamed", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: false)
    var usedNames = Set(items.map { FileNaming.collisionKey($0.lastPathComponent) })
    var seenNames: Set<String> = []
    var folders: [URL] = []
    var namesByFolder: [URL: [String]] = [:]

    for item in items {
      var name = item.lastPathComponent
      var folder = item.deletingLastPathComponent()
      if !seenNames.insert(FileNaming.collisionKey(name)).inserted {
        name = FileNaming.firstFreeName(for: name) {
          usedNames.insert(FileNaming.collisionKey($0)).inserted
        }
        folder = copies
        try Task.checkCancellation()
        try FileManager.default.copyItem(at: item, to: copies.appending(component: name))
      }
      if namesByFolder[folder] == nil {
        folders.append(folder)
      }
      namesByFolder[folder, default: []].append(name)
    }

    return folders.flatMap { folder in
      let names = namesByFolder[folder] ?? []
      return stride(from: 0, to: names.count, by: Self.itemsPerInvocation).map { start in
        let end = min(start + Self.itemsPerInvocation, names.count)
        return Batch(folder: folder, names: Array(names[start..<end]))
      }
    }
  }

  // MARK: Helpers

  private func run(
    _ tool: String,
    _ arguments: [String],
    in folder: URL,
    acceptedStatuses: Set<Int32> = [0]
  ) async throws {
    let status = try await CommandLineTool.run(tool, arguments, in: folder)
    guard acceptedStatuses.contains(status) else {
      let name = URL(filePath: tool).lastPathComponent
      throw ArchiveError.toolFailed(name, status: status)
    }
  }

  /// Strips the trailing `.extension` consistently across Darwin and Linux.
  ///
  /// `NSString.deletingPathExtension` leaves names such as `..zip` untouched on Darwin.
  private static func archiveStem(of filename: String) -> String {
    guard let dot = filename.lastIndex(of: ".") else { return filename }
    return String(filename[..<dot])
  }

  private static func safeName(_ candidate: String) -> String {
    candidate.isEmpty || candidate == "." || candidate == ".." || candidate == "/"
      ? "Archive" : candidate
  }

  /// Provides a private folder on the same volume as `folder` and removes it afterwards.
  private func withWorkspace(
    near folder: URL,
    _ body: (URL) async throws -> URL
  ) async throws -> URL {
    let workspace = try FileManager.default.url(
      for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
    defer { FileManager.default.discard(workspace) }
    return try await body(workspace)
  }
}
