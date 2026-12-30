import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginBookmarks

/// The Command Palette, the lifecycle, organizing and settings.
@MainActor
struct BookmarksPluginTests {
  private let epoch = Date(timeIntervalSinceReferenceDate: 0)

  private static func uuid(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
  }

  private func seeded(
    count: Int, prepare: (BookmarksFixture) -> Void = { _ in }
  ) throws -> BookmarksFixture {
    try BookmarksFixture { fixture in
      let bookmarks = (1...max(count, 1)).prefix(count).map { number in
        Bookmark(
          id: Self.uuid(1000 + number), url: "https://example.com/page/\(number)",
          title: "Page \(number)", folderID: nil, tags: number == 3 ? ["swift", "mac"] : [],
          note: number == 4 ? "remember the keynote" : "", createdAt: epoch,
          updatedAt: epoch + Double(number))
      }
      fixture.store.initial = BookmarkStoreLoad(
        library: BookmarkLibrary(sanitizing: [], bookmarks: Array(bookmarks)))
      prepare(fixture)
    }
  }

  // MARK: Lifecycle

  @Test func startRunsAndPromptsNothing() throws {
    let fixture = try BookmarksFixture()
    #expect(!BookmarksPlugin.manifest.isEnabledByDefault)
    #expect(BookmarksPlugin.manifest.tabGroup == .tools)
    #expect(fixture.automation.executed.isEmpty)
    #expect(fixture.automation.accessQueries.isEmpty)
    #expect(fixture.automation.promptCount == 0)
    #expect(fixture.opener.opened.isEmpty)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.commandKeys == [BookmarksPlugin.CommandKey.saveCurrentTab])
  }

  @Test func aDisabledPluginIsNeverBuilt() throws {
    var built = 0
    let hub = NotchRig(store: InMemoryStore())
    hub.settings.setEnabled(false, for: BookmarksPlugin.manifest.id)
    try hub.plugins.register(BookmarksPlugin.self) {
      BookmarksPlugin(services: {
        built += 1
        fatalError("services of a disabled plugin must not be built")
      })
    }
    #expect(built == 0)
    #expect(hub.plugins.activePlugin(BookmarksPlugin.manifest.id) == nil)
    #expect(hub.commands.search("").isEmpty)
  }

  @Test func stopLeavesNothingBehind() async throws {
    let fixture = try seeded(count: 3)
    let model = try fixture.model()
    fixture.automation.showPage("https://example.com/new", title: "New")
    try fixture.command(BookmarksPlugin.CommandKey.saveCurrentTab).perform()
    await settle()
    #expect(!fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 1)

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    await settle()

    #expect(fixture.hub.plugins.activePlugin(fixture.id) == nil)
    #expect(fixture.commandKeys.isEmpty)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)

    // Nothing the stopped model is asked to do has any effect.
    let executed = fixture.automation.executed.count
    let saved = fixture.store.saved.count
    model.saveCurrentTab(origin: .palette)
    model.connect()
    model.refreshConnection()
    await settle()
    #expect(fixture.automation.executed.count == executed)
    #expect(fixture.automation.promptCount == 0)
    #expect(fixture.store.saved.count == saved)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func enablingAgainReloadsTheLibrary() throws {
    let fixture = try seeded(count: 2)
    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    #expect(try fixture.model().library.bookmarks.count == 2)
    #expect(fixture.commandKeys.count == 3)
  }

  @Test func aDamagedFileIsReported() throws {
    let fixture = try BookmarksFixture { $0.store.initial.recoveredFromDamage = true }
    #expect(try fixture.model().recoveredFromDamage)
  }

  // MARK: Command Palette

  @Test func offersOneSaveCommandAndOneCommandPerBookmark() throws {
    let fixture = try seeded(count: 3)
    let keys = fixture.commandKeys
    #expect(keys.count == 4)
    #expect(keys.contains(BookmarksPlugin.CommandKey.saveCurrentTab))
    let prefix = BookmarksPlugin.CommandKey.bookmarkPrefix
    #expect(keys.filter { $0.hasPrefix(prefix) }.count == 3)
    #expect(
      try fixture.model().library.bookmarks.allSatisfy { keys.contains(prefix + $0.id.uuidString) })
  }

  @Test func bookmarkCommandsAreCappedAndNewestFirst() throws {
    let fixture = try seeded(count: 60)
    let prefix = BookmarksPlugin.CommandKey.bookmarkPrefix
    let keys = fixture.commandKeys.filter { $0.hasPrefix(prefix) }
    #expect(keys.count == BookmarksModel.paletteBookmarkLimit)

    let titles = Set(fixture.hub.commands.search("").map(\.command.title))
    #expect(titles.contains("Page 60"))
    #expect(titles.contains("Page 41"))
    #expect(!titles.contains("Page 40"))
    #expect(!titles.contains("Page 1"))
    // The whole palette stays small: the save command and the capped bookmarks.
    #expect(fixture.hub.commands.search("").count == 1 + BookmarksModel.paletteBookmarkLimit)
  }

  @Test func theLibraryStillHoldsEverythingTheCapHides() throws {
    let fixture = try seeded(count: 60)
    let model = try fixture.model()
    model.searchQuery = "page 1"
    #expect(model.results.contains { $0.title == "Page 1" })
  }

  @Test func paletteFindsBookmarksByTitleTagUrlAndNote() throws {
    let fixture = try seeded(count: 6)
    func titles(_ query: String) -> [String] {
      fixture.hub.commands.search(query).map(\.command.title)
    }
    #expect(titles("page 5") == ["Page 5"])
    #expect(titles("swift") == ["Page 3"])  // tag
    #expect(titles("keynote") == ["Page 4"])  // note
    #expect(titles("example").count == 6)  // URL words
    #expect(titles("bookmark").count == 7)  // every bookmark and the save command
    #expect(titles("zzz").isEmpty)
  }

  @Test func saveCommandKeywords() throws {
    let fixture = try BookmarksFixture()
    let found = fixture.hub.commands.search("save tab").first
    #expect(found?.command.title == "Save Current Tab to Bookmarks")
    #expect(fixture.hub.commands.search("bookmark").first?.id.key == "save-current-tab")
  }

  @Test func performingABookmarkCommandOpensItThroughTheOpener() throws {
    let fixture = try seeded(count: 2)
    let id = try fixture.model().library.bookmarks[0].id
    try fixture.command(BookmarksPlugin.CommandKey.bookmarkPrefix + id.uuidString).perform()
    #expect(fixture.opener.opened == [URL(string: "https://example.com/page/2")!])
  }

  @Test func theSaveCommandSavesAndAnnouncesIt() async throws {
    let fixture = try BookmarksFixture()
    fixture.automation.showPage("https://example.com/new", title: "New page")

    try fixture.command(BookmarksPlugin.CommandKey.saveCurrentTab).perform()
    await settle()

    let model = try fixture.model()
    #expect(model.library.bookmarks.map(\.title) == ["New page"])
    let activity = try #require(fixture.activities.first)
    #expect(activity.title == "Saved to Bookmarks")
    #expect(activity.content == .text("New page"))
    #expect(activity.priority == .timeSensitive)
    #expect(activity.action == nil)
    // The new bookmark is already a palette command.
    #expect(fixture.commandKeys.count == 2)
  }

  @Test func theNoticeEndsByItself() async throws {
    let fixture = try BookmarksFixture()
    fixture.automation.showPage("https://example.com/new", title: "New page")
    try fixture.command(BookmarksPlugin.CommandKey.saveCurrentTab).perform()
    await settle()
    #expect(fixture.clock.sleeperCount == 1)

    await fixture.clock.advance(by: BookmarksModel.feedbackDuration - 1)
    #expect(fixture.activities.count == 1)
    await fixture.clock.advance(by: 1)

    #expect(fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func aNewNoticeReplacesTheOldOneAndItsTimer() async throws {
    let fixture = try BookmarksFixture()
    fixture.automation.showPage("https://example.com/a", title: "A")
    try fixture.command(BookmarksPlugin.CommandKey.saveCurrentTab).perform()
    await settle()
    await fixture.clock.advance(by: 3)

    fixture.automation.showPage("https://example.com/b", title: "B")
    try fixture.command(BookmarksPlugin.CommandKey.saveCurrentTab).perform()
    await settle()
    #expect(fixture.clock.sleeperCount == 1)
    #expect(fixture.activities.map(\.content) == [.text("B")])

    await fixture.clock.advance(by: 3)
    #expect(fixture.activities.count == 1)  // the first timer is gone
    await fixture.clock.advance(by: 1)
    #expect(fixture.activities.isEmpty)
  }

  @Test func savingFromTheNotchShowsNoNotice() async throws {
    let fixture = try BookmarksFixture()
    fixture.automation.showPage("https://example.com/a", title: "A")
    try fixture.model().saveCurrentTab()
    await settle()
    #expect(fixture.activities.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func aFailureFromThePaletteSaysWhy() async throws {
    let fixture = try BookmarksFixture()
    try fixture.command(BookmarksPlugin.CommandKey.saveCurrentTab).perform()
    await settle()
    let activity = try #require(fixture.activities.first)
    #expect(activity.content == .text("No browser open"))
    #expect(activity.action == nil)
  }

  @Test func aMissingPermissionOffersConnectAsACommand() async throws {
    let fixture = try BookmarksFixture()
    fixture.automation.showPage("https://example.com/a", title: "A")
    fixture.automation.access[.safari] = .undetermined
    #expect(!fixture.commandKeys.contains(BookmarksPlugin.CommandKey.connect))

    try fixture.command(BookmarksPlugin.CommandKey.saveCurrentTab).perform()
    await settle()

    let activity = try #require(fixture.activities.first)
    #expect(activity.content == .text("Allow access to Safari"))
    #expect(activity.action == LiveActivity.Action(title: "Connect", commandKey: "connect"))
    #expect(fixture.commandKeys.contains(BookmarksPlugin.CommandKey.connect))
    #expect(fixture.automation.promptCount == 0)

    try fixture.command(BookmarksPlugin.CommandKey.connect).perform()
    await settle()

    #expect(fixture.automation.promptCount == 1)
    #expect(!fixture.commandKeys.contains(BookmarksPlugin.CommandKey.connect))
    // The palette is closed by now, so the outcome is announced.
    #expect(fixture.activities.map(\.content) == [.text("Allowed. Save the tab again.")])
    try fixture.command(BookmarksPlugin.CommandKey.saveCurrentTab).perform()
    await settle()
    #expect(try fixture.model().library.bookmarks.count == 1)
  }

  @Test func aStoredAddressThatIsNotSafeIsNeverOpened() throws {
    let fixture = try BookmarksFixture()
    let model = try fixture.model()
    let tampered = Bookmark(
      id: Self.uuid(1), url: "file:///etc/passwd", title: "x", folderID: nil, tags: [], note: "",
      createdAt: epoch, updatedAt: epoch)

    model.open(tampered)

    #expect(fixture.opener.opened.isEmpty)
    #expect(model.openFailure != nil)
  }

  @Test func anOpenerThatFailsIsReported() throws {
    let fixture = try seeded(count: 1)
    fixture.opener.succeeds = false
    let model = try fixture.model()
    model.open(model.library.bookmarks[0])
    #expect(model.openFailure == "Could not open the page.")
    fixture.opener.succeeds = true
    model.open(model.library.bookmarks[0])
    #expect(model.openFailure == nil)
  }

  @Test func theLoadedLibraryNeverHoldsAnUnsafeAddress() throws {
    let fixture = try BookmarksFixture { fixture in
      let bad = Bookmark(
        id: Self.uuid(1), url: "javascript:alert(1)", title: "bad", folderID: nil, tags: [],
        note: "", createdAt: epoch, updatedAt: epoch)
      fixture.store.initial = BookmarkStoreLoad(
        library: BookmarkLibrary(sanitizing: [], bookmarks: [bad]))
    }
    #expect(try fixture.model().library.bookmarks.isEmpty)
  }

  // MARK: Organizing

  @Test func organizingIsSavedAndReachesThePalette() throws {
    let fixture = try seeded(count: 2)
    let model = try fixture.model()
    let target = model.library.bookmarks[0]

    let folder = try model.addFolder(named: "Reading")
    try model.update(
      target.id,
      with: BookmarkEdit(title: "Renamed", folderID: folder.id, tags: ["Rust"], note: "later"))

    #expect(fixture.store.saved.count == 2)
    #expect(fixture.store.saved.last == model.library)
    #expect(fixture.hub.commands.search("renamed").count == 1)
    #expect(fixture.hub.commands.search("rust").count == 1)  // the new tag
    #expect(fixture.hub.commands.search("reading").count == 1)  // the folder name
    #expect(fixture.hub.commands.search("later").count == 1)  // the note
    #expect(!fixture.hub.commands.search("").map(\.command.title).contains("Page 2"))

    try model.deleteBookmark(target.id)
    #expect(fixture.hub.commands.search("renamed").isEmpty)
    #expect(fixture.commandKeys.count == 2)
  }

  @Test func foldersFilterAndSearchCombine() throws {
    let fixture = try seeded(count: 4)
    let model = try fixture.model()
    let folder = try model.addFolder(named: "Work")
    let first = model.library.bookmarks[0]
    let second = model.library.bookmarks[1]
    try model.update(
      first.id, with: BookmarkEdit(title: "Alpha", folderID: folder.id, tags: [], note: ""))
    try model.update(
      second.id, with: BookmarkEdit(title: "Alpha two", folderID: nil, tags: [], note: ""))

    #expect(model.results.count == 4)
    model.folderFilter = .folder(folder.id)
    #expect(model.results.map(\.id) == [first.id])
    model.folderFilter = .unfiled
    #expect(model.results.count == 3)
    model.folderFilter = .all
    model.searchQuery = "alpha"
    #expect(Set(model.results.map(\.id)) == [first.id, second.id])
    model.folderFilter = .folder(folder.id)
    #expect(model.results.map(\.id) == [first.id])

    try model.deleteFolder(folder.id)
    #expect(model.folderFilter == .all)
    #expect(model.library.bookmark(first.id)?.folderID == nil)
    #expect(model.results.count == 2)
  }

  @Test func aRuleThatFailsLeavesTheLibraryAndTheStoreAlone() throws {
    let fixture = try seeded(count: 1)
    let model = try fixture.model()
    let before = model.library
    #expect(throws: BookmarkLibrary.Failure.invalidFolderName) { try model.addFolder(named: " ") }
    #expect(throws: BookmarkLibrary.Failure.bookmarkNotFound) {
      try model.deleteBookmark(Self.uuid(424242))
    }
    #expect(model.library == before)
    #expect(fixture.store.saved.isEmpty)
  }

  @Test func aStoreThatFailsKeepsTheChangeInMemory() throws {
    let fixture = try seeded(count: 1)
    let model = try fixture.model()
    fixture.store.failsToSave = true
    try model.addFolder(named: "Work")
    #expect(model.library.folders.count == 1)
    #expect(model.storageError != nil)
  }

  // MARK: Settings

  @Test func theBrowserChoiceSurvivesAnotherEnable() throws {
    let fixture = try BookmarksFixture()
    try fixture.model().settings.values.browser = .brave
    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    #expect(try fixture.model().settings.values.browser == .brave)
  }

  @Test func anUnknownOrDamagedChoiceFallsBackToAutomatic() throws {
    let decoder = JSONDecoder()
    for json in [#"{"browser":"netscape"}"#, "{}", #"{"browser":3}"#, #"{"other":true}"#] {
      let values = try decoder.decode(BookmarksSettings.Values.self, from: Data(json.utf8))
      #expect(values.browser == .automatic)
    }
  }
}
