import Foundation
import Testing

@testable import PluginFileConverter

struct LocalOutputWorkspaceTests {
  private func makeTempRoot() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appending(component: "fc-ws-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  @Test func sessionDirectoryIsCreatedLazilyWith0700AndDeletedOnCleanup() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let workspace = LocalOutputWorkspace(baseDirectory: root)
    #expect(workspace.currentSessionDirectory == nil)

    let out1 = try workspace.allocateOutputURL(for: "photo.png", target: .jpg)
    let sessionDir = try #require(workspace.currentSessionDirectory)
    let attrs = try FileManager.default.attributesOfItem(atPath: sessionDir.path)
    let mode = try #require(attrs[.posixPermissions] as? NSNumber)
    #expect(mode.intValue & 0o777 == 0o700)

    try workspace.writeNewOutputFile(Data("hello".utf8), to: out1)
    #expect(workspace.isValidOutput(out1))
    #expect(workspace.outputByteCount(for: out1) == 5)

    workspace.cleanup()
    #expect(workspace.currentSessionDirectory == nil)
    #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
    #expect(!workspace.isValidOutput(out1))

    // Idempotent cleanup and post-cleanup refusal.
    workspace.cleanup()
    #expect(throws: ConversionError.workspaceClosed) {
      _ = try workspace.allocateOutputURL(for: "again.png", target: .jpg)
    }
  }

  @Test func uniqueOutputNamesAvoidCollisions() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let workspace = LocalOutputWorkspace(baseDirectory: root)
    defer { workspace.cleanup() }

    let first = try workspace.allocateOutputURL(for: "doc.txt", target: .pdf)
    let second = try workspace.allocateOutputURL(for: "doc.txt", target: .pdf)
    let third = try workspace.allocateOutputURL(for: "doc.txt", target: .pdf)

    #expect(first.lastPathComponent == "doc.pdf")
    #expect(second.lastPathComponent == "doc 2.pdf")
    #expect(third.lastPathComponent == "doc 3.pdf")
  }

  @Test func refusesSymlinkAndDirectoryInputs() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let workspace = LocalOutputWorkspace(baseDirectory: root)
    defer { workspace.cleanup() }

    let realFile = root.appending(component: "real.png")
    try Data("data".utf8).write(to: realFile)
    #expect(try workspace.validateRegularInput(realFile) == 4)

    let symlink = root.appending(component: "link.png")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: realFile)
    #expect(throws: ConversionError.symlinkRefused("link.png")) {
      _ = try workspace.validateRegularInput(symlink)
    }
    #expect(throws: ConversionError.symlinkRefused("link.png")) {
      _ = try workspace.readRegularFileData(at: symlink, maxBytes: 1024)
    }

    let dirNamedLikeFile = root.appending(component: "fake.png", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dirNamedLikeFile, withIntermediateDirectories: true)
    #expect(throws: ConversionError.notARegularFile("fake.png")) {
      _ = try workspace.validateRegularInput(dirNamedLikeFile)
    }
  }

  @Test func enforcesReadSizeCapAndRefusesOutsideOutputOperations() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let workspace = LocalOutputWorkspace(baseDirectory: root)
    defer { workspace.cleanup() }

    let bigFile = root.appending(component: "big.txt")
    try Data(repeating: 0x41, count: 100).write(to: bigFile)
    #expect(throws: ConversionError.fileTooLarge(name: "big.txt", maxBytes: 50)) {
      _ = try workspace.readRegularFileData(at: bigFile, maxBytes: 50)
    }

    _ = try workspace.allocateOutputURL(for: "seed.png", target: .jpg)
    let outside = root.appending(component: "outside.jpg")
    #expect(throws: ConversionError.invalidOutputPath) {
      try workspace.writeNewOutputFile(Data("x".utf8), to: outside)
    }

    try Data("keep".utf8).write(to: outside)
    workspace.removeOutput(at: outside)
    #expect(FileManager.default.fileExists(atPath: outside.path))
  }

  @Test func refusesOutputSymlinkReplacement() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let workspace = LocalOutputWorkspace(baseDirectory: root)
    defer { workspace.cleanup() }

    let target = root.appending(component: "victim.txt")
    try Data("victim".utf8).write(to: target)

    let out = try workspace.allocateOutputURL(for: "note.md", target: .pdf)
    try FileManager.default.createSymbolicLink(at: out, withDestinationURL: target)

    #expect(!workspace.isValidOutput(out))
    #expect(workspace.outputByteCount(for: out) == nil)
    #expect(throws: (any Error).self) {
      try workspace.writeNewOutputFile(Data("overwrite".utf8), to: out)
    }
    #expect(try String(contentsOf: target, encoding: .utf8) == "victim")
  }
}
