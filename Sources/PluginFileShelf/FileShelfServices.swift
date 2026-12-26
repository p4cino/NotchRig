import Foundation

/// Hands files to AirDrop.
@MainActor
protocol AirDropService {
  /// Opens the AirDrop window. Returns `false` if AirDrop cannot send these files.
  func share(_ files: [URL]) -> Bool
}

/// The parts of Finder and the open panel that pinned folders need.
@MainActor
protocol WorkspaceService {
  /// Returns `false` if the folder could not be opened.
  func open(_ folder: URL) -> Bool
  /// Lets the user pick folders. Cancelling the surrounding task dismisses the panel.
  func chooseFolders() async -> [URL]
}

/// Everything the shelf does outside its own state, replaceable in tests.
struct FileShelfServices {
  var archive: any ArchiveService
  var airDrop: any AirDropService
  var workspace: any WorkspaceService
}
