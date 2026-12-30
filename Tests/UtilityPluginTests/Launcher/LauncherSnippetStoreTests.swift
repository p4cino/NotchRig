import Foundation
import NotchTestSupport
import Testing

@testable import PluginLauncher

@MainActor
struct LauncherSnippetStoreTests {
  private let folder = try! TemporaryFolder()
  private let epoch = Date(timeIntervalSinceReferenceDate: 500)

  private func makeStore() -> FileSnippetStore {
    FileSnippetStore(
      directory: folder.url.appending(path: "Launcher", directoryHint: .isDirectory))
  }

  private func sampleLibrary() throws -> LauncherSnippetLibrary {
    var library = LauncherSnippetLibrary()
    try library.add(
      LauncherSnippetDraft(
        title: "Email\u{202E} Signature\nLine",
        keyword: " ;sig\t",
        body: "Pozdrawiam,\r\nJan\u{202E} Kowalski"
      ),
      now: epoch,
      id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    )
    return library
  }

  @Test func missingFileLoadsEmptyLibrary() {
    let loaded = makeStore().load()
    #expect(loaded.library.snippets.isEmpty)
    #expect(!loaded.recoveredFromDamage)
    #expect(!loaded.refusedSymbolicLink)
  }

  @Test func sanitizesFieldsAndRoundTripsAtomicallyWithPrivatePermissions() throws {
    let store = makeStore()
    let library = try sampleLibrary()
    #expect(library.snippets[0].title == "Email Signature Line")
    #expect(library.snippets[0].keyword == ";sig")
    #expect(library.snippets[0].body == "Pozdrawiam,\nJan Kowalski")

    try store.save(library)
    try store.save(library)  // atomic replacement leaves no temp file

    #expect(try folder.names(in: "Launcher") == ["snippets.json"])
    let fileAttrs = try FileManager.default.attributesOfItem(
      atPath: folder.path("Launcher/snippets.json"))
    #expect((fileAttrs[.posixPermissions] as? Int) == 0o600)
    let dirAttrs = try FileManager.default.attributesOfItem(atPath: folder.path("Launcher"))
    #expect((dirAttrs[.posixPermissions] as? Int) == 0o700)

    let loaded = makeStore().load()
    #expect(loaded.library == library)
    #expect(!loaded.recoveredFromDamage)
    #expect(!loaded.refusedSymbolicLink)
  }

  @Test func enforcesLengthAndCountBounds() throws {
    var library = LauncherSnippetLibrary()
    let longDraft = LauncherSnippetDraft(
      title: String(repeating: "a", count: LauncherText.titleLimit + 50),
      keyword: String(repeating: "k", count: LauncherText.keywordLimit + 50),
      body: String(repeating: "b", count: LauncherText.bodyLimit + 500)
    )
    let added = try library.add(longDraft, now: epoch, id: UUID())
    #expect(added.title.count == LauncherText.titleLimit)
    #expect(added.keyword.count == LauncherText.keywordLimit)
    #expect(added.body.count == LauncherText.bodyLimit)

    var full = LauncherSnippetLibrary()
    for index in 0..<LauncherSnippetLibrary.maximumSnippets {
      try full.add(
        LauncherSnippetDraft(title: "Snippet \(index)", body: "Body \(index)"),
        now: epoch + Double(index),
        id: UUID()
      )
    }
    #expect(throws: LauncherSnippetLibrary.Failure.libraryFull) {
      try full.add(LauncherSnippetDraft(title: "Overflow", body: "Text"), now: epoch, id: UUID())
    }
  }

  @Test func validatesCrudErrors() throws {
    var library = LauncherSnippetLibrary()
    #expect(throws: LauncherSnippetLibrary.Failure.invalidTitle) {
      try library.add(LauncherSnippetDraft(title: "   ", body: "hello"), now: epoch, id: UUID())
    }
    #expect(throws: LauncherSnippetLibrary.Failure.invalidBody) {
      try library.add(LauncherSnippetDraft(title: "Title", body: " \n "), now: epoch, id: UUID())
    }

    let id = UUID()
    try library.add(LauncherSnippetDraft(title: "Original", body: "v1"), now: epoch, id: id)
    try library.update(
      id, with: LauncherSnippetDraft(title: "Updated", keyword: ";u", body: "v2"), now: epoch + 5)
    #expect(library.snippet(id)?.title == "Updated")
    #expect(library.snippet(id)?.keyword == ";u")
    #expect(library.snippet(id)?.body == "v2")

    try library.delete(id)
    #expect(library.snippets.isEmpty)
    #expect(throws: LauncherSnippetLibrary.Failure.snippetNotFound) {
      try library.delete(id)
    }
  }

  @Test func corruptFilesAreSetAsideButANewerFileIsLeftAlone() throws {
    let store = makeStore()
    try folder.file("Launcher/snippets.json", "{ broken json")
    let first = store.load()
    #expect(first.recoveredFromDamage)
    #expect(!first.isReadOnly)
    #expect(first.library.snippets.isEmpty)
    #expect(try folder.text("Launcher/snippets.damaged.json") == "{ broken json")

    // A file written by a newer build is not damage. Renaming it would hide it from that build,
    // and the empty library that follows would overwrite it on the next save, so it stays in place
    // and saving is refused instead.
    try folder.file("Launcher/snippets.json", #"{"version": 99, "snippets": []}"#)
    let second = store.load()
    #expect(!second.recoveredFromDamage)
    #expect(second.isReadOnly)
    #expect(second.library.snippets.isEmpty)
    #expect(try folder.text("Launcher/snippets.json") == #"{"version": 99, "snippets": []}"#)
  }

  @Test func refusesSymbolicLinkDirectoryAndFile() throws {
    let elsewhere = try TemporaryFolder()
    try FileManager.default.createSymbolicLink(
      at: folder.url.appending(path: "Launcher"), withDestinationURL: elsewhere.url)
    let dirStore = makeStore()
    #expect(throws: FileSnippetStore.StorageError.symbolicLink) {
      try dirStore.save(try sampleLibrary())
    }
    let dirLoaded = dirStore.load()
    #expect(dirLoaded.refusedSymbolicLink)
    #expect(dirLoaded.library.snippets.isEmpty)
    #expect(try elsewhere.names().isEmpty)

    let fileFolder = try TemporaryFolder()
    let targetFolder = try TemporaryFolder()
    try targetFolder.file("target.json", "{}")
    try FileManager.default.createDirectory(
      at: fileFolder.url.appending(path: "Launcher"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: fileFolder.url.appending(path: "Launcher/snippets.json"),
      withDestinationURL: targetFolder.url.appending(path: "target.json"))
    let fileStore = FileSnippetStore(
      directory: fileFolder.url.appending(path: "Launcher", directoryHint: .isDirectory))
    #expect(throws: FileSnippetStore.StorageError.symbolicLink) {
      try fileStore.save(try sampleLibrary())
    }
    #expect(fileStore.load().refusedSymbolicLink)
    #expect(try targetFolder.text("target.json") == "{}")
  }

  @Test func defaultDirectoryIsUnderApplicationSupport() {
    let path = FileSnippetStore.defaultDirectory().path(percentEncoded: false)
    #expect(path.hasSuffix("NotchRig/PluginLauncher/"))
  }
}
