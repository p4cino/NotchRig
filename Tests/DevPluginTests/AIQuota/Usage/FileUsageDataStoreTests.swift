import Foundation
import Testing

@testable import PluginAIQuota

@Suite("FileUsageDataStore")
struct FileUsageDataStoreTests {
  private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "AIUsageStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  @Test func savesAndLoadsAndRemoves() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = FileUsageDataStore(
      directory: root.appending(path: "sub"), name: "c.json", maximumLoadBytes: 1_000)

    #expect(store.load() == nil)
    store.save(Data("hello".utf8))
    #expect(store.load() == Data("hello".utf8))
    store.remove()
    #expect(store.load() == nil)
  }

  @Test func theFileIsPrivateToTheUser() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = FileUsageDataStore(
      directory: root.appending(path: "sub"), name: "c.json", maximumLoadBytes: 1_000)
    store.save(Data("x".utf8))

    let file = try FileManager.default.attributesOfItem(
      atPath: root.appending(path: "sub/c.json").path)
    let folder = try FileManager.default.attributesOfItem(atPath: root.appending(path: "sub").path)
    #expect(file[.posixPermissions] as? Int == 0o600)
    #expect(folder[.posixPermissions] as? Int == 0o700)
  }

  @Test func anExistingLooseFolderIsTightenedAndNoTemporaryFileIsLeftBehind() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    let store = FileUsageDataStore(directory: root, name: "c.json", maximumLoadBytes: 1_000)
    store.save(Data("one".utf8))
    store.save(Data("two".utf8))

    let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
    #expect(attributes[.posixPermissions] as? Int == 0o700)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["c.json"])
    #expect(store.load() == Data("two".utf8))
  }

  @Test func aDirectoryOrDeviceInPlaceOfTheFileIsNotRead() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: root.appending(path: "c.json"), withIntermediateDirectories: false)
    #expect(
      FileUsageDataStore(directory: root, name: "c.json", maximumLoadBytes: 1_000).load() == nil)
  }

  @Test func aFileLargerThanTheLimitIsNotReadAndNotWritten() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = FileUsageDataStore(directory: root, name: "c.json", maximumLoadBytes: 10)
    store.save(Data(repeating: 1, count: 11))
    #expect(store.load() == nil)

    try Data(repeating: 1, count: 50).write(to: root.appending(path: "c.json"))
    #expect(store.load() == nil)
  }

  @Test func aSymbolicLinkIsNeitherReadNorWrittenThrough() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appending(path: "target.txt")
    try Data("secret".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(
      at: root.appending(path: "c.json"), withDestinationURL: target)
    let store = FileUsageDataStore(directory: root, name: "c.json", maximumLoadBytes: 1_000)

    #expect(store.load() == nil)
    store.save(Data("overwritten".utf8))
    #expect(try Data(contentsOf: target) == Data("secret".utf8))
    store.remove()
    #expect(FileManager.default.fileExists(atPath: target.path))
  }

  @Test func aSymbolicLinkAsTheFolderIsNotWrittenThrough() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let elsewhere = root.appending(path: "elsewhere", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    let link = root.appending(path: "link", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)

    FileUsageDataStore(directory: link, name: "c.json", maximumLoadBytes: 1_000).save(
      Data("x".utf8))
    #expect(!FileManager.default.fileExists(atPath: elsewhere.appending(path: "c.json").path))
  }
}
