import Foundation

/// Creates and expands ZIP archives. Both operations stop when the surrounding task is cancelled.
protocol ArchiveService: Sendable {
  /// Archives `items` in `folder` under a name that is not taken yet, and returns the archive.
  func zip(_ items: [URL], into folder: URL) async throws -> URL
  /// Expands `archive` next to itself under a name that is not taken yet, and returns the result.
  func unzip(_ archive: URL) async throws -> URL
}

enum ArchiveError: LocalizedError, Equatable {
  case nothingToArchive
  case empty
  case malformed
  case encrypted
  /// The archive tries to write outside the folder it is expanded into.
  case unsafeEntry(String)
  case toolFailed(String, status: Int32)

  var errorDescription: String? {
    switch self {
    case .nothingToArchive: L10n.string("There are no files left to archive.")
    case .empty: L10n.string("The archive is empty.")
    case .malformed: L10n.string("The archive is damaged or is not a ZIP file.")
    case .encrypted: L10n.string("Password-protected archives are not supported.")
    case .unsafeEntry(let name):
      L10n.format("The archive is unsafe: “%@” points outside its folder.", name)
    case .toolFailed(let tool, let status):
      L10n.format("%1$@ failed with status %2$d.", tool, status)
    }
  }
}
