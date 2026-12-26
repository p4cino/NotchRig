import Foundation

struct Bookmark: Identifiable, Codable, Hashable, Sendable {
  let id: UUID
  /// A validated `http` or `https` URL, as the browser reported it.
  var url: String
  var title: String
  var folderID: UUID?
  var tags: [String]
  var note: String
  let createdAt: Date
  var updatedAt: Date

  /// Host without `www.`, or the stored text if the URL cannot be read (it always can: the
  /// library validates on load).
  var displayHost: String {
    (try? BookmarkURL.validate(url))?.displayHost ?? url
  }
}

struct BookmarkFolder: Identifiable, Codable, Hashable, Sendable {
  let id: UUID
  var name: String
}

/// What the editor changes of one bookmark.
struct BookmarkEdit: Equatable, Sendable {
  var title: String
  var folderID: UUID?
  var tags: [String]
  var note: String
}

/// The folders and bookmarks, and every rule about them. A plain value: no I/O, no clock, no
/// random numbers (the caller supplies dates and ids), so each rule is a unit test.
struct BookmarkLibrary: Equatable, Sendable {
  static let maximumBookmarks = 5000
  static let maximumFolders = 100

  enum Failure: Error, Equatable {
    case libraryFull
    case invalidFolderName
    case folderNameTaken
    case tooManyFolders
    case folderNotFound
    case bookmarkNotFound
  }

  struct SaveOutcome: Equatable, Sendable {
    let bookmark: Bookmark
    /// `false` when the URL was already saved and the existing bookmark was refreshed.
    let isNew: Bool
  }

  /// In the order they were created.
  private(set) var folders: [BookmarkFolder] = []
  /// Most recently saved or changed first.
  private(set) var bookmarks: [Bookmark] = []

  init() {}

  /// Repairs what a hand-edited or older file may hold: drops bookmarks whose URL is not safe,
  /// merges duplicates (of an address or of an id), forgets unknown folders and cleans every
  /// text.
  init(sanitizing folders: [BookmarkFolder], bookmarks: [Bookmark]) {
    for folder in folders.prefix(Self.maximumFolders) {
      let name = BookmarkText.folderName(folder.name)
      guard !name.isEmpty, !self.folders.contains(where: { $0.id == folder.id }),
        !hasFolder(named: name, except: nil)
      else { continue }
      self.folders.append(BookmarkFolder(id: folder.id, name: name))
    }
    var keys: Set<String> = []
    var ids: Set<UUID> = []
    for var bookmark in bookmarks.prefix(Self.maximumBookmarks) {
      guard let page = try? BookmarkURL.validate(bookmark.url), !ids.contains(bookmark.id),
        keys.insert(page.key).inserted
      else { continue }
      ids.insert(bookmark.id)
      bookmark.url = page.string
      bookmark.title = Self.title(BookmarkText.title(bookmark.title), for: page)
      bookmark.tags = BookmarkText.tags(bookmark.tags)
      bookmark.note = BookmarkText.note(bookmark.note)
      if let folderID = bookmark.folderID, !self.folders.contains(where: { $0.id == folderID }) {
        bookmark.folderID = nil
      }
      self.bookmarks.append(bookmark)
    }
    sort()
  }

  // MARK: Bookmarks

  func bookmark(_ id: Bookmark.ID) -> Bookmark? {
    bookmarks.first { $0.id == id }
  }

  func bookmark(forKey key: String) -> Bookmark? {
    bookmarks.first { (try? BookmarkURL.validate($0.url))?.key == key }
  }

  /// Saves a page, or refreshes the bookmark of the same URL: it keeps its id, folder, tags and
  /// note, and takes the new title (if there is one) and a new date.
  mutating func save(
    _ page: BookmarkURL,
    title: String,
    now: Date,
    id: @autoclosure () -> UUID
  ) throws(Failure) -> SaveOutcome {
    let cleanTitle = BookmarkText.title(title)
    if let index = bookmarks.firstIndex(where: {
      (try? BookmarkURL.validate($0.url))?.key == page.key
    }) {
      if !cleanTitle.isEmpty {
        bookmarks[index].title = cleanTitle
      }
      bookmarks[index].updatedAt = now
      let merged = bookmarks[index]
      sort()
      return SaveOutcome(bookmark: merged, isNew: false)
    }
    guard bookmarks.count < Self.maximumBookmarks else { throw .libraryFull }
    let bookmark = Bookmark(
      id: id(),
      url: page.string,
      title: Self.title(cleanTitle, for: page),
      folderID: nil,
      tags: [],
      note: "",
      createdAt: now,
      updatedAt: now
    )
    bookmarks.append(bookmark)
    sort()
    return SaveOutcome(bookmark: bookmark, isNew: true)
  }

  mutating func update(_ id: Bookmark.ID, with edit: BookmarkEdit, now: Date) throws(Failure) {
    guard let index = bookmarks.firstIndex(where: { $0.id == id }) else {
      throw .bookmarkNotFound
    }
    if let folderID = edit.folderID, !folders.contains(where: { $0.id == folderID }) {
      throw .folderNotFound
    }
    let page = try? BookmarkURL.validate(bookmarks[index].url)
    let title = BookmarkText.title(edit.title)
    bookmarks[index].title = title.isEmpty ? (page?.displayHost ?? bookmarks[index].url) : title
    bookmarks[index].folderID = edit.folderID
    bookmarks[index].tags = BookmarkText.tags(edit.tags)
    bookmarks[index].note = BookmarkText.note(edit.note)
    bookmarks[index].updatedAt = now
    sort()
  }

  mutating func deleteBookmark(_ id: Bookmark.ID) throws(Failure) {
    guard let index = bookmarks.firstIndex(where: { $0.id == id }) else {
      throw .bookmarkNotFound
    }
    bookmarks.remove(at: index)
  }

  // MARK: Folders

  func folder(_ id: BookmarkFolder.ID) -> BookmarkFolder? {
    folders.first { $0.id == id }
  }

  @discardableResult
  mutating func addFolder(named name: String, id: UUID) throws(Failure) -> BookmarkFolder {
    let clean = try validFolderName(name, except: nil)
    guard folders.count < Self.maximumFolders else { throw .tooManyFolders }
    let folder = BookmarkFolder(id: id, name: clean)
    folders.append(folder)
    return folder
  }

  mutating func renameFolder(_ id: BookmarkFolder.ID, to name: String) throws(Failure) {
    guard let index = folders.firstIndex(where: { $0.id == id }) else { throw .folderNotFound }
    folders[index].name = try validFolderName(name, except: id)
  }

  /// The bookmarks of the folder are kept and become unfiled.
  mutating func deleteFolder(_ id: BookmarkFolder.ID) throws(Failure) {
    guard let index = folders.firstIndex(where: { $0.id == id }) else { throw .folderNotFound }
    folders.remove(at: index)
    for position in bookmarks.indices where bookmarks[position].folderID == id {
      bookmarks[position].folderID = nil
    }
  }

  // MARK: Private

  private func validFolderName(_ name: String, except id: UUID?) throws(Failure) -> String {
    let clean = BookmarkText.folderName(name)
    guard !clean.isEmpty else { throw .invalidFolderName }
    guard !hasFolder(named: clean, except: id) else { throw .folderNameTaken }
    return clean
  }

  private func hasFolder(named name: String, except id: UUID?) -> Bool {
    let folded = BookmarkText.fold(name)
    return folders.contains { $0.id != id && BookmarkText.fold($0.name) == folded }
  }

  private static func title(_ title: String, for page: BookmarkURL) -> String {
    title.isEmpty ? page.displayHost : title
  }

  private mutating func sort() {
    bookmarks.sort {
      $0.updatedAt == $1.updatedAt
        ? $0.id.uuidString < $1.id.uuidString
        : $0.updatedAt > $1.updatedAt
    }
  }
}
