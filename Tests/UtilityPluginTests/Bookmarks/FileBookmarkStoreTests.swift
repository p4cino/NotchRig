import Foundation
import NotchTestSupport
import Testing

@testable import PluginBookmarks

@MainActor
struct FileBookmarkStoreTests {
  private let folder = try! TemporaryFolder()
  private let date = Date(timeIntervalSinceReferenceDate: 1000)

  private func makeStore() -> FileBookmarkStore {
    FileBookmarkStore(
      directory: folder.url.appending(path: "Bookmarks", directoryHint: .isDirectory))
  }

  private func sampleLibrary() throws -> BookmarkLibrary {
    var library = BookmarkLibrary()
    let work = try library.addFolder(named: "Work", id: UUID())
    let saved = try library.save(
      try BookmarkURL.validate("https://example.com/a?b=c#d"), title: "Zażółć gęślą jaźń",
      now: date, id: UUID()
    ).bookmark
    try library.update(
      saved.id,
      with: BookmarkEdit(title: saved.title, folderID: work.id, tags: ["x", "y"], note: "l1\nl2"),
      now: date + 5)
    return library
  }

  @Test func missingFileIsAnEmptyLibrary() {
    let loaded = makeStore().load()
    #expect(loaded.library == BookmarkLibrary())
    #expect(!loaded.recoveredFromDamage)
  }

  @Test func roundTripsEverything() throws {
    let store = makeStore()
    let library = try sampleLibrary()
    try store.save(library)

    let loaded = makeStore().load()
    #expect(loaded.library == library)
    #expect(!loaded.recoveredFromDamage)
  }

  @Test func writesPrivatelyAndLeavesNoTemporaryFile() throws {
    let store = makeStore()
    try store.save(try sampleLibrary())
    try store.save(try sampleLibrary())  // replaces

    #expect(try folder.names(in: "Bookmarks") == ["bookmarks.json"])
    let attributes = try FileManager.default.attributesOfItem(
      atPath: folder.path("Bookmarks/bookmarks.json"))
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
    let directory = try FileManager.default.attributesOfItem(atPath: folder.path("Bookmarks"))
    #expect((directory[.posixPermissions] as? Int) == 0o700)
  }

  @Test func writesReadableJsonWithTheSavedAddress() throws {
    let store = makeStore()
    try store.save(try sampleLibrary())
    let text = try folder.text("Bookmarks/bookmarks.json")
    #expect(text.contains("\"version\" : 1"))
    #expect(text.contains("\"https://example.com/a?b=c#d\""))
    #expect(text.contains("\"title\" : \"Zażółć gęślą jaźń\""))
  }

  @Test func aDamagedFileIsSetAsideNotOverwritten() throws {
    try folder.file("Bookmarks/bookmarks.json", "{ this is not json")
    let store = makeStore()

    let loaded = store.load()
    #expect(loaded.library == BookmarkLibrary())
    #expect(loaded.recoveredFromDamage)
    #expect(try folder.text("Bookmarks/bookmarks.damaged.json") == "{ this is not json")
    #expect(!folder.exists("Bookmarks/bookmarks.json"))

    try store.save(try sampleLibrary())
    #expect(try folder.text("Bookmarks/bookmarks.damaged.json") == "{ this is not json")
  }

  @Test func anEarlierDamagedCopyIsNeverReplaced() throws {
    let store = makeStore()
    try folder.file("Bookmarks/bookmarks.json", "first damage")
    _ = store.load()
    try folder.file("Bookmarks/bookmarks.json", "second damage")
    _ = store.load()
    try folder.file("Bookmarks/bookmarks.json", "third damage")
    _ = store.load()

    #expect(try folder.text("Bookmarks/bookmarks.damaged.json") == "first damage")
    #expect(try folder.text("Bookmarks/bookmarks.damaged.2.json") == "second damage")
    #expect(try folder.text("Bookmarks/bookmarks.damaged.3.json") == "third damage")
  }

  @Test func twoEntriesWithOneIdDoNotBreakTheLoad() throws {
    let shared = UUID().uuidString
    try folder.file(
      "Bookmarks/bookmarks.json",
      """
      {"version": 1, "folders": [], "bookmarks": [
        {"id": "\(shared)", "url": "https://example.com/a", "title": "A", "tags": [], "note": "",
         "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z"},
        {"id": "\(shared)", "url": "https://example.com/b", "title": "B", "tags": [], "note": "",
         "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z"}
      ]}
      """)
    let library = makeStore().load().library
    #expect(library.bookmarks.count == 1)
    #expect(Set(library.bookmarks.map(\.id)).count == 1)
  }

  @Test func aNewerFileIsSetAsideToo() throws {
    try folder.file(
      "Bookmarks/bookmarks.json", #"{"version": 99, "folders": [], "bookmarks": []}"#)
    let loaded = makeStore().load()
    #expect(loaded.recoveredFromDamage)
    #expect(folder.exists("Bookmarks/bookmarks.damaged.json"))
  }

  @Test func unsafeEntriesAreDroppedOnLoad() throws {
    let good = UUID().uuidString
    let bad = UUID().uuidString
    try folder.file(
      "Bookmarks/bookmarks.json",
      """
      {"version": 1, "folders": [], "bookmarks": [
        {"id": "\(good)", "url": "https://example.com/", "title": "Good", "tags": [], "note": "",
         "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z"},
        {"id": "\(bad)", "url": "javascript:alert(1)", "title": "Bad", "tags": [], "note": "",
         "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z"}
      ]}
      """)
    let loaded = makeStore().load()
    #expect(loaded.library.bookmarks.map(\.title) == ["Good"])
    #expect(!loaded.recoveredFromDamage)
  }

  @Test func refusesASymbolicLinkDirectory() throws {
    let elsewhere = try TemporaryFolder()
    try FileManager.default.createSymbolicLink(
      at: folder.url.appending(path: "Bookmarks"), withDestinationURL: elsewhere.url)
    let store = makeStore()

    #expect(throws: FileBookmarkStore.StorageError.symbolicLink) {
      try store.save(try sampleLibrary())
    }
    #expect(try elsewhere.names().isEmpty)
    #expect(store.load().library == BookmarkLibrary())
  }

  @Test func refusesASymbolicLinkFile() throws {
    let elsewhere = try TemporaryFolder()
    try elsewhere.file("target.json", "{}")
    try FileManager.default.createDirectory(
      at: folder.url.appending(path: "Bookmarks"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: folder.url.appending(path: "Bookmarks/bookmarks.json"),
      withDestinationURL: elsewhere.url.appending(path: "target.json"))

    #expect(throws: FileBookmarkStore.StorageError.symbolicLink) {
      try makeStore().save(try sampleLibrary())
    }
    #expect(try elsewhere.text("target.json") == "{}")
  }

  @Test func defaultLocationIsInsideApplicationSupport() {
    let path = FileBookmarkStore.defaultDirectory().path(percentEncoded: false)
    #expect(path.hasSuffix("NotchRig/PluginBookmarks/"))
  }
}
