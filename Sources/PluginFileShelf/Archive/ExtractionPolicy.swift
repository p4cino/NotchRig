import Foundation

/// Rejects archives that would write or point outside the folder they are expanded into
/// ("zip slip").
///
/// `unzip` has protections of its own; these checks do not rely on them.
enum ExtractionPolicy {
  /// Checks the declared entries before anything is extracted.
  static func validate(_ entries: [ZipListing.Entry]) throws {
    guard !entries.contains(where: \.isEncrypted) else { throw ArchiveError.encrypted }
    var linkOwners: [[String]: Int] = [:]
    var paths: [(entryIndex: Int, name: [UInt8], components: [String])] = []
    for (index, entry) in entries.enumerated() {
      for name in [entry.name, entry.unicodeName].compactMap(\.self) {
        guard let components = safeComponents(of: name) else { throw unsafe(name) }
        // Folded the way a macOS volume does, so "Link" and "link/file" are recognized as related.
        let folded = components.map(FileNaming.collisionKey)
        paths.append((index, name, folded))
        if entry.isSymbolicLink {
          if let owner = linkOwners[folded], owner != index {
            throw unsafe(name)
          }
          linkOwners[folded] = index
        }
      }
    }
    guard !linkOwners.isEmpty else { return }
    if let entry = entries.first(where: \.isNameAmbiguous) { throw unsafe(entry.name) }
    for path in paths {
      for length in 1...path.components.count {
        if let owner = linkOwners[Array(path.components.prefix(length))],
          length < path.components.count || owner != path.entryIndex
        {
          throw unsafe(path.name)
        }
      }
    }
  }

  /// Checks what was actually extracted: every symbolic link must stay inside `root`.
  ///
  /// Folders that cannot be searched are rejected, because they could hide such a link.
  static func validateLinks(in root: URL) throws {
    let files = FileManager.default
    let rootType = try? files.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType
    switch rootType {
    case .typeRegular:
      return
    case .typeSymbolicLink:
      let target =
        (try? files.destinationOfSymbolicLink(atPath: root.path)) ?? root.lastPathComponent
      throw ArchiveError.unsafeEntry(target)
    case .typeDirectory:
      guard files.isReadableFile(atPath: root.path), files.isExecutableFile(atPath: root.path)
      else {
        throw ArchiveError.unsafeEntry(root.lastPathComponent)
      }
      try validateDirectory(root, relativePrefix: "", depth: 0)
    default:
      throw ArchiveError.unsafeEntry(root.lastPathComponent)
    }
  }

  private static func validateDirectory(
    _ directory: URL,
    relativePrefix: String,
    depth: Int
  ) throws {
    let files = FileManager.default
    let names: [String]
    do {
      names = try files.contentsOfDirectory(atPath: directory.path)
    } catch {
      throw ArchiveError.unsafeEntry(
        relativePrefix.isEmpty ? directory.lastPathComponent : relativePrefix)
    }
    for name in names {
      let relativePath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
      let item = directory.appending(component: name)
      let type = try? files.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType
      switch type {
      case .typeRegular:
        continue
      case .typeSymbolicLink:
        guard
          let destination = try? files.destinationOfSymbolicLink(atPath: item.path),
          isSafeLink(to: destination, atDepth: depth)
        else { throw ArchiveError.unsafeEntry(relativePath) }
      case .typeDirectory:
        guard files.isReadableFile(atPath: item.path), files.isExecutableFile(atPath: item.path)
        else { throw ArchiveError.unsafeEntry(relativePath) }
        try validateDirectory(item, relativePrefix: relativePath, depth: depth + 1)
      default:
        throw ArchiveError.unsafeEntry(relativePath)
      }
    }
  }

  /// Whether a link that lies `depth` folders below the root cannot leave it.
  ///
  /// ".." may only come first: after another component it could follow a second link and end up
  /// somewhere else than the text suggests.
  static func isSafeLink(to destination: String, atDepth depth: Int) -> Bool {
    let components = destination.utf8.split(
      separator: UInt8(ascii: "/"), omittingEmptySubsequences: false
    ).map(Array.init)
    guard let first = components.first, !first.isEmpty else { return false }
    let steps = components.filter { $0 != current }
    let ascents = steps.prefix { $0 == parent }.count
    return ascents <= depth && !steps.dropFirst(ascents).contains(parent)
  }

  private static let current = Array(".".utf8)
  private static let parent = Array("..".utf8)

  /// Splits an entry's name, or returns `nil` if the name is absolute or contains "..".
  ///
  /// Works on bytes because a combining mark after a slash forms a single `Character` with it,
  /// which would hide the separator. A backslash counts as one too: some tools write it.
  private static func safeComponents(of name: [UInt8]) -> [String]? {
    let isSeparator = { (byte: UInt8) in byte == UInt8(ascii: "/") || byte == UInt8(ascii: "\\") }
    guard let first = name.first, !isSeparator(first), !name.contains(0) else { return nil }
    let components = name.split(whereSeparator: isSeparator).map(Array.init)
    guard !components.contains(parent) else { return nil }
    let filtered = components.filter { $0 != current }
    guard !filtered.isEmpty else { return nil }
    return filtered.map { String(decoding: $0, as: UTF8.self) }
  }

  private static func unsafe(_ name: [UInt8]) -> ArchiveError {
    .unsafeEntry(String(decoding: name, as: UTF8.self))
  }
}
