import Foundation
import Testing

@testable import PluginNotchTerminal

@Suite("NotchTerminalHistoryStore")
@MainActor
struct NotchTerminalHistoryStoreTests {
  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "notch-terminal-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test("Saves with 0700 dir and 0600 file, enforces 50-entry cap, and reloads")
  func savesWithStrictPermissionsAndCap() throws {
    let dir = try makeTempDir().appending(path: "store", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

    let store = FileTerminalHistoryStore(directory: dir)
    let entries = (0..<60).map { index in
      TerminalHistoryEntry(
        id: UUID(),
        command: "echo \(index)",
        workingDirectory: "/tmp",
        usedShellMode: false,
        startedAt: Date(timeIntervalSince1970: Double(1_700_000_000 + index)),
        durationSeconds: 0.1,
        exitCode: 0,
        wasCancelled: false,
        timedOut: false,
        wasTruncated: false
      )
    }

    try store.save(entries)

    let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
    let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
    #expect(dirPerms == 0o700)

    let fileURL = dir.appending(path: FileTerminalHistoryStore.fileName)
    let fileAttrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    let filePerms = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
    #expect(filePerms == 0o600)

    let loaded = store.load()
    #expect(!loaded.recoveredFromDamage)
    #expect(loaded.entries.count == FileTerminalHistoryStore.maximumEntries)
    #expect(loaded.entries.first?.command == "echo 0")
  }

  @Test("Refuses symlink file and symlink directory")
  func refusesSymlinks() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }

    let realFile = root.appending(path: "target.json")
    try Data("{}".utf8).write(to: realFile)
    let storeDir = root.appending(path: "store", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
    let linkFile = storeDir.appending(path: FileTerminalHistoryStore.fileName)
    try FileManager.default.createSymbolicLink(at: linkFile, withDestinationURL: realFile)

    let store = FileTerminalHistoryStore(directory: storeDir)
    #expect(throws: FileTerminalHistoryStore.StorageError.symbolicLink) {
      try store.save([])
    }
    #expect(store.load().entries.isEmpty)

    let realDir = root.appending(path: "real-dir", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
    let linkDir = root.appending(path: "link-dir", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

    let dirLinkStore = FileTerminalHistoryStore(directory: linkDir)
    #expect(throws: FileTerminalHistoryStore.StorageError.symbolicLink) {
      try dirLinkStore.save([])
    }
  }

  @Test("Sets aside corrupt JSON without destroying it")
  func recoversFromCorruptFile() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let fileURL = dir.appending(path: FileTerminalHistoryStore.fileName)
    try Data("not valid json".utf8).write(to: fileURL)

    let store = FileTerminalHistoryStore(directory: dir)
    let loaded = store.load()
    #expect(loaded.recoveredFromDamage)
    #expect(loaded.entries.isEmpty)

    let corruptURL = dir.appending(path: FileTerminalHistoryStore.corruptFileName)
    #expect(FileManager.default.fileExists(atPath: corruptURL.path))
  }
}
