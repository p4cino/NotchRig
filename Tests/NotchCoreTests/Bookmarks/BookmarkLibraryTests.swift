import Foundation
import Testing

@testable import PluginBookmarks

struct BookmarkLibraryTests {
  private let start = Date(timeIntervalSinceReferenceDate: 1000)

  private static func uuid(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
  }

  private func page(_ text: String) throws -> BookmarkURL {
    try BookmarkURL.validate(text)
  }

  @discardableResult
  private func save(
    _ library: inout BookmarkLibrary,
    _ url: String,
    _ title: String = "Title",
    at offset: TimeInterval = 0,
    id: Int = 1
  ) throws -> BookmarkLibrary.SaveOutcome {
    try library.save(
      try page(url), title: title, now: start + offset, id: Self.uuid(id))
  }

  // MARK: Saving

  @Test func savesANewBookmark() throws {
    var library = BookmarkLibrary()
    let outcome = try save(&library, "https://www.example.com/a", "  A  title\n")

    #expect(outcome.isNew)
    #expect(outcome.bookmark.title == "A title")
    #expect(outcome.bookmark.url == "https://www.example.com/a")
    #expect(outcome.bookmark.folderID == nil)
    #expect(outcome.bookmark.tags.isEmpty)
    #expect(outcome.bookmark.createdAt == start)
    #expect(library.bookmarks == [outcome.bookmark])
  }

  @Test func titleFallsBackToTheHost() throws {
    var library = BookmarkLibrary()
    #expect(try save(&library, "https://www.example.com/a", " \n ").bookmark.title == "example.com")
  }

  @Test func hostileTitleIsCleanedButKeptAsText() throws {
    var library = BookmarkLibrary()
    let title = "\u{202E}evil\" & (do shell script \"x\")\n\tend tell\u{0}"
    let saved = try save(&library, "https://example.com/", title).bookmark
    #expect(saved.title == "evil\" & (do shell script \"x\") end tell")
  }

  @Test func titleIsCapped() throws {
    var library = BookmarkLibrary()
    let saved = try save(&library, "https://example.com/", String(repeating: "x", count: 1000))
    #expect(saved.bookmark.title.count == BookmarkText.titleLimit)
  }

  // MARK: Duplicates

  @Test func theSameUrlIsMergedNotDuplicated() throws {
    var library = BookmarkLibrary()
    let first = try save(&library, "https://example.com/a", "Old", at: 0, id: 1).bookmark
    try library.update(
      first.id,
      with: BookmarkEdit(title: "Old", folderID: nil, tags: ["swift"], note: "keep me"),
      now: start + 1
    )

    let again = try save(&library, "HTTPS://Example.com:443/a#top", "New", at: 50, id: 2)

    #expect(!again.isNew)
    #expect(library.bookmarks.count == 1)
    #expect(again.bookmark.id == first.id)
    #expect(again.bookmark.title == "New")
    #expect(again.bookmark.tags == ["swift"])
    #expect(again.bookmark.note == "keep me")
    #expect(again.bookmark.createdAt == start)
    #expect(again.bookmark.updatedAt == start + 50)
    #expect(again.bookmark.url == "https://example.com/a")  // the stored address is kept
  }

  @Test func mergeKeepsTheOldTitleWhenTheNewOneIsEmpty() throws {
    var library = BookmarkLibrary()
    try save(&library, "https://example.com/a", "Keep")
    let again = try save(&library, "https://example.com/a", "", at: 5, id: 2)
    #expect(again.bookmark.title == "Keep")
  }

  @Test func mergeKeepsTheFolder() throws {
    var library = BookmarkLibrary()
    let folder = try library.addFolder(named: "Work", id: Self.uuid(90))
    let saved = try save(&library, "https://example.com/a").bookmark
    try library.update(
      saved.id, with: BookmarkEdit(title: "T", folderID: folder.id, tags: [], note: ""),
      now: start)
    let again = try save(&library, "https://example.com/a", at: 5, id: 2)
    #expect(again.bookmark.folderID == folder.id)
  }

  @Test func differentFragmentsOfOnePageMergeButRoutesDoNot() throws {
    var library = BookmarkLibrary()
    try save(&library, "https://example.com/a#one", id: 1)
    try save(&library, "https://example.com/a#two", id: 2)
    #expect(library.bookmarks.count == 1)
    try save(&library, "https://example.com/app#/inbox", id: 3)
    try save(&library, "https://example.com/app#/sent", id: 4)
    #expect(library.bookmarks.count == 3)
  }

  @Test func mostRecentlyChangedComesFirst() throws {
    var library = BookmarkLibrary()
    try save(&library, "https://example.com/1", at: 0, id: 1)
    try save(&library, "https://example.com/2", at: 10, id: 2)
    try save(&library, "https://example.com/3", at: 20, id: 3)
    try save(&library, "https://example.com/1", at: 30, id: 4)
    #expect(library.bookmarks.map(\.url).map { $0.suffix(1) } == ["1", "3", "2"])
  }

  @Test func refusesBeyondTheLimit() throws {
    var library = BookmarkLibrary()
    let bookmarks = (0..<BookmarkLibrary.maximumBookmarks).map {
      Bookmark(
        id: Self.uuid($0 + 1), url: "https://example.com/\($0)", title: "t", folderID: nil,
        tags: [], note: "", createdAt: start, updatedAt: start)
    }
    library = BookmarkLibrary(sanitizing: [], bookmarks: bookmarks)
    #expect(library.bookmarks.count == BookmarkLibrary.maximumBookmarks)

    #expect(throws: BookmarkLibrary.Failure.libraryFull) {
      try library.save(
        try BookmarkURL.validate("https://example.com/new"), title: "x", now: start,
        id: Self.uuid(99999))
    }
    // A page that is already there still merges when the library is full.
    let merged = try library.save(
      try BookmarkURL.validate("https://example.com/7"), title: "again", now: start, id: UUID())
    #expect(!merged.isNew)
  }

  // MARK: Editing

  @Test func updatesTitleFolderTagsAndNote() throws {
    var library = BookmarkLibrary()
    let folder = try library.addFolder(named: "Reading", id: Self.uuid(90))
    let saved = try save(&library, "https://example.com/a").bookmark

    try library.update(
      saved.id,
      with: BookmarkEdit(
        title: "  Better title ", folderID: folder.id, tags: ["#Swift", "swift", " Mac OS ", ""],
        note: " a note\r\nwith lines\u{7} "),
      now: start + 9
    )

    let updated = try #require(library.bookmark(saved.id))
    #expect(updated.title == "Better title")
    #expect(updated.folderID == folder.id)
    #expect(updated.tags == ["swift", "mac os"])
    #expect(updated.note == "a note\nwith lines")
    #expect(updated.updatedAt == start + 9)
  }

  @Test func emptyTitleFallsBackToTheHost() throws {
    var library = BookmarkLibrary()
    let saved = try save(&library, "https://www.example.com/a").bookmark
    try library.update(
      saved.id, with: BookmarkEdit(title: " ", folderID: nil, tags: [], note: ""), now: start)
    #expect(library.bookmark(saved.id)?.title == "example.com")
  }

  @Test func updateRejectsUnknownBookmarkAndFolder() throws {
    var library = BookmarkLibrary()
    let saved = try save(&library, "https://example.com/a").bookmark
    let edit = BookmarkEdit(title: "t", folderID: Self.uuid(777), tags: [], note: "")
    #expect(throws: BookmarkLibrary.Failure.folderNotFound) {
      try library.update(saved.id, with: edit, now: start)
    }
    #expect(throws: BookmarkLibrary.Failure.bookmarkNotFound) {
      try library.update(Self.uuid(555), with: edit, now: start)
    }
    #expect(library.bookmark(saved.id)?.title == "Title")
  }

  @Test func deletesABookmark() throws {
    var library = BookmarkLibrary()
    let saved = try save(&library, "https://example.com/a").bookmark
    try library.deleteBookmark(saved.id)
    #expect(library.bookmarks.isEmpty)
    #expect(throws: BookmarkLibrary.Failure.bookmarkNotFound) {
      try library.deleteBookmark(saved.id)
    }
  }

  @Test func tagsAreLimited() {
    let many = (0..<50).map { "tag\($0)" }
    #expect(BookmarkText.tags(many).count == BookmarkText.tagsPerBookmark)
    #expect(BookmarkText.tag(String(repeating: "x", count: 100))?.count == BookmarkText.tagLimit)
    #expect(BookmarkText.tag("  ### ") == nil)
    #expect(BookmarkText.tags(["Café", "cafe", "CAFÉ"]) == ["café"])
    #expect(BookmarkText.parseTags("a, b\nc,, ,A") == ["a", "b", "c"])
  }

  @Test func noteIsCapped() {
    #expect(BookmarkText.note(String(repeating: "n", count: 5000)).count == BookmarkText.noteLimit)
    #expect(BookmarkText.note("\u{202E}x\u{0}y") == "xy")
  }

  // MARK: Folders

  @Test func folderCrud() throws {
    var library = BookmarkLibrary()
    let work = try library.addFolder(named: "  Work  ", id: Self.uuid(1))
    let home = try library.addFolder(named: "Home", id: Self.uuid(2))
    #expect(library.folders.map(\.name) == ["Work", "Home"])

    try library.renameFolder(work.id, to: "Office")
    #expect(library.folder(work.id)?.name == "Office")
    try library.renameFolder(home.id, to: "Home")  // its own name is not a clash

    try library.deleteFolder(work.id)
    #expect(library.folders.map(\.name) == ["Home"])
  }

  @Test func folderNamesAreUniqueIgnoringCaseAndDiacritics() throws {
    var library = BookmarkLibrary()
    try library.addFolder(named: "Café", id: Self.uuid(1))
    #expect(throws: BookmarkLibrary.Failure.folderNameTaken) {
      try library.addFolder(named: "cafe", id: Self.uuid(2))
    }
    let other = try library.addFolder(named: "Other", id: Self.uuid(3))
    #expect(throws: BookmarkLibrary.Failure.folderNameTaken) {
      try library.renameFolder(other.id, to: "CAFÉ")
    }
    #expect(throws: BookmarkLibrary.Failure.invalidFolderName) {
      try library.addFolder(named: " \n ", id: Self.uuid(4))
    }
    #expect(throws: BookmarkLibrary.Failure.folderNotFound) {
      try library.renameFolder(Self.uuid(9), to: "x")
    }
  }

  @Test func deletingAFolderKeepsItsBookmarks() throws {
    var library = BookmarkLibrary()
    let folder = try library.addFolder(named: "Work", id: Self.uuid(90))
    let saved = try save(&library, "https://example.com/a").bookmark
    try library.update(
      saved.id, with: BookmarkEdit(title: "T", folderID: folder.id, tags: ["x"], note: "n"),
      now: start)

    try library.deleteFolder(folder.id)

    let kept = try #require(library.bookmark(saved.id))
    #expect(kept.folderID == nil)
    #expect(kept.tags == ["x"])
    #expect(throws: BookmarkLibrary.Failure.folderNotFound) {
      try library.deleteFolder(folder.id)
    }
  }

  @Test func foldersAreLimited() throws {
    var library = BookmarkLibrary()
    for number in 0..<BookmarkLibrary.maximumFolders {
      try library.addFolder(named: "Folder \(number)", id: Self.uuid(number + 1))
    }
    #expect(throws: BookmarkLibrary.Failure.tooManyFolders) {
      try library.addFolder(named: "One more", id: Self.uuid(5000))
    }
  }

  // MARK: Repairing a loaded file

  @Test func sanitizingDropsUnsafeAndDuplicateBookmarksAndUnknownFolders() {
    func bookmark(_ number: Int, _ url: String, folder: UUID? = nil) -> Bookmark {
      Bookmark(
        id: Self.uuid(number), url: url, title: "  T\n\(number) ", folderID: folder,
        tags: ["B", "b"], note: "n\u{0}", createdAt: start, updatedAt: start + Double(number))
    }
    let folder = BookmarkFolder(id: Self.uuid(100), name: " Work ")
    let library = BookmarkLibrary(
      sanitizing: [
        folder, BookmarkFolder(id: Self.uuid(101), name: "work"),
        BookmarkFolder(id: Self.uuid(102), name: " "),
      ],
      bookmarks: [
        bookmark(1, "https://example.com/a", folder: folder.id),
        bookmark(2, "javascript:alert(1)"),
        bookmark(3, "file:///etc/passwd"),
        bookmark(4, "https://example.com/a#dup"),
        bookmark(5, "https://example.com/b", folder: Self.uuid(999)),
      ]
    )

    #expect(library.folders == [BookmarkFolder(id: Self.uuid(100), name: "Work")])
    #expect(library.bookmarks.map(\.id) == [Self.uuid(5), Self.uuid(1)])
    let first = library.bookmark(Self.uuid(1))
    #expect(first?.title == "T 1")
    #expect(first?.tags == ["b"])
    #expect(first?.note == "n")
    #expect(first?.folderID == folder.id)
    #expect(library.bookmark(Self.uuid(5))?.folderID == nil)
  }
}
