import Foundation

@testable import PluginFileShelf

@MainActor
final class FakeAirDrop: AirDropService {
  private(set) var shared: [[URL]] = []
  var isAvailable = true

  func share(_ files: [URL]) -> Bool {
    guard isAvailable else { return false }
    shared.append(files)
    return true
  }
}

@MainActor
final class FakeWorkspace: WorkspaceService {
  private(set) var opened: [URL] = []
  var canOpen = true
  var foldersToChoose: [URL] = []

  func open(_ folder: URL) -> Bool {
    opened.append(folder)
    return canOpen
  }

  func chooseFolders() async -> [URL] { foldersToChoose }
}

/// An archive job that never finishes on its own.
actor StalledArchive: ArchiveService {
  private(set) var startedJobs = 0
  private(set) var cancelledJobs = 0

  func zip(_ items: [URL], into folder: URL) async throws -> URL { try await stall() }
  func unzip(_ archive: URL) async throws -> URL { try await stall() }

  private func stall() async throws -> URL {
    startedJobs += 1
    do {
      try await Task.sleep(for: .seconds(3600))
    } catch {
      cancelledJobs += 1
      throw error
    }
    throw ArchiveError.empty
  }
}
