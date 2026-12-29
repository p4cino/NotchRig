import Foundation
import NotchTestSupport
import Testing

@testable import PluginTeleprompter

@MainActor
struct TeleprompterScriptStoreTests {
  private let folder: TemporaryFolder

  init() throws {
    folder = try TemporaryFolder()
  }

  private func store(_ subfolder: String = "Teleprompter") -> FileTeleprompterScriptStore {
    FileTeleprompterScriptStore(
      directory: folder.url.appending(path: subfolder, directoryHint: .isDirectory))
  }

  @Test func aMissingFileIsAnEmptyScriptWithoutANotice() {
    let load = store().load()
    #expect(load == TeleprompterScriptLoad(text: "", notice: nil))
    // Loading creates nothing.
    #expect(!folder.exists("Teleprompter"))
  }

  @Test func savesAndLoadsAgain() throws {
    let store = store()
    let text = "Hello\n\"quoted\" — ünïcödé 🎤\n\tTabbed\n"
    try store.save(text)
    #expect(store.load() == TeleprompterScriptLoad(text: text))
    #expect(self.store().load().text == text)
  }

  @Test func theFolderIsPrivateAndNoTemporaryFileIsLeftBehind() throws {
    let store = store()
    try store.save("One")
    try store.save("Two")
    #expect(try folder.names(in: "Teleprompter") == [FileTeleprompterScriptStore.fileName])
    let attributes = try FileManager.default.attributesOfItem(
      atPath: folder.path("Teleprompter"))
    #expect((attributes[.posixPermissions] as? Int ?? 0) & 0o077 == 0)
  }

  @Test func savingReplacesThePreviousScript() throws {
    let store = store()
    try store.save("One")
    try store.save("Two")
    #expect(store.load().text == "Two")
  }

  @Test func aScriptOfExactlyTheLimitIsKeptAndOneByteMoreIsRefused() throws {
    let store = store()
    let atLimit = String(repeating: "a", count: TeleprompterLimits.maxScriptBytes)
    try store.save(atLimit)
    #expect(store.load().text == atLimit)

    #expect(throws: TeleprompterScriptError.tooLarge) {
      try store.save(atLimit + "a")
    }
    // The refused save left the previous script alone.
    #expect(store.load().text == atLimit)
  }

  @Test func theLimitCountsBytesNotCharacters() {
    let emoji = String(repeating: "🎤", count: TeleprompterLimits.maxScriptBytes / 4 + 1)
    #expect(throws: TeleprompterScriptError.tooLarge) {
      try store().save(emoji)
    }
  }

  @Test func damagedJSONGivesAnEmptyScriptAndANotice() throws {
    try folder.write("{ not json", to: "Teleprompter/script.json")
    let load = store().load()
    #expect(load.text.isEmpty)
    #expect(load.notice != nil)
  }

  @Test func aFileWithATextOverTheLimitIsRefused() throws {
    let big = String(repeating: "a", count: TeleprompterLimits.maxScriptBytes + 1)
    try folder.write(#"{"version":1,"text":"\#(big)"}"#, to: "Teleprompter/script.json")
    let load = store().load()
    #expect(load.text.isEmpty)
    #expect(load.notice != nil)
  }

  @Test func aFileOverTheSizeLimitIsNotRead() throws {
    let big = String(repeating: " ", count: TeleprompterLimits.maxFileBytes + 1)
    try folder.write(#"{"version":1,"text":"x"}"# + big, to: "Teleprompter/script.json")
    #expect(store().load().notice != nil)
  }

  @Test func aSymbolicLinkIsNotFollowed() throws {
    let target = try folder.file("elsewhere.json", #"{"version":1,"text":"secret"}"#)
    try FileManager.default.createDirectory(
      at: folder.url.appending(path: "Teleprompter"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: folder.url.appending(path: "Teleprompter/script.json"), withDestinationURL: target)
    let load = store().load()
    #expect(load.text.isEmpty)
    #expect(load.notice != nil)
  }

  @Test func aFolderInPlaceOfTheFileIsNotAScript() throws {
    try FileManager.default.createDirectory(
      at: folder.url.appending(path: "Teleprompter/script.json"),
      withIntermediateDirectories: true)
    #expect(store().load().notice != nil)
    #expect(throws: TeleprompterScriptError.writeFailed) {
      try store().save("x")
    }
  }

  @Test func aFailingWriteIsReported() throws {
    // The "folder" is a file, so it cannot be created.
    try folder.write("", to: "Blocked")
    #expect(throws: TeleprompterScriptError.writeFailed) {
      try store("Blocked/Teleprompter").save("x")
    }
  }

  @Test func theDefaultFolderIsOurOwnFolderOfTheUsersApplicationSupport() {
    let directory = FileTeleprompterScriptStore.defaultDirectory
    #expect(directory.lastPathComponent == "PluginTeleprompter")
    #expect(directory.deletingLastPathComponent().lastPathComponent == "NotchHub")
  }
}
