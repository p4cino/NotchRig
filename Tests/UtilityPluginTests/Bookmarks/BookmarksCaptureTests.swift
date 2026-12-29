import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginBookmarks

/// Saving the active tab: every browser, every way it can go wrong, and what never happens.
@MainActor
struct BookmarksCaptureTests {
  private let fixture: BookmarksFixture
  private var automation: FakeBrowserAutomation { fixture.automation }

  init() throws {
    fixture = try BookmarksFixture()
  }

  private func save(_ model: BookmarksModel) async {
    model.saveCurrentTab()
    await settle()
  }

  private func failure(_ model: BookmarksModel) -> BookmarkFailure? {
    if case .failed(let failure) = model.captureState { return failure }
    return nil
  }

  // MARK: Success

  @Test(arguments: BookmarkBrowser.allCases)
  func savesTheActiveTabOfEachBrowser(browser: BookmarkBrowser) async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/page?x=1", title: "Example page", in: browser)

    await save(model)

    let bookmark = try #require(model.library.bookmarks.first)
    #expect(model.library.bookmarks.count == 1)
    #expect(bookmark.url == "https://example.com/page?x=1")
    #expect(bookmark.title == "Example page")
    #expect(model.captureState == .saved(title: "Example page", browser: browser, isNew: true))
    #expect(automation.executed == [BrowserCaptureScript.script(for: browser)])
    #expect(fixture.store.saved.last == model.library)
  }

  @Test func savingTheSamePageAgainMergesIt() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/a", title: "First")
    await save(model)
    let id = try #require(model.library.bookmarks.first?.id)
    try model.update(
      id, with: BookmarkEdit(title: "First", folderID: nil, tags: ["keep"], note: "n"))

    await fixture.clock.advance(by: 60)
    automation.showPage("https://EXAMPLE.com/a#section", title: "Second")
    await save(model)

    #expect(model.library.bookmarks.count == 1)
    let merged = try #require(model.library.bookmarks.first)
    #expect(merged.id == id)
    #expect(merged.title == "Second")
    #expect(merged.tags == ["keep"])
    #expect(merged.note == "n")
    #expect(model.captureState == .saved(title: "Second", browser: .safari, isNew: false))
  }

  // MARK: Injection

  @Test func aHostileTitleIsOnlyDataAndNothingElseRuns() async throws {
    let model = try fixture.model()
    let hostile = [
      #"" & (do shell script "touch /tmp/pwned") & ""#,
      "x\nend tell\ntell application \"Finder\" to quit\ntell application \"Safari\"",
      "quote \" apostrophe ' backslash \\ \u{1F} separator",
      "\u{202E}\u{0}tail",
    ]
    for (offset, title) in hostile.enumerated() {
      await fixture.clock.advance(by: 1)
      automation.showPage("https://example.com/\(offset)", title: title)
      await save(model)
      let saved = try #require(model.library.bookmark(forKey: "https://example.com/\(offset)"))
      #expect(!saved.title.contains("\n"))
      #expect(!saved.title.unicodeScalars.contains("\u{0}"))
    }
    #expect(model.library.bookmarks.map(\.title).contains(hostile[0]))
    #expect(automation.executed.count == hostile.count)

    // Searching, opening and the palette with those titles run no script at all.
    model.searchQuery = "shell"
    #expect(model.results.count == 1)
    for bookmark in model.library.bookmarks { model.open(bookmark) }
    for command in fixture.hub.commands.search("") where command.id.key.hasPrefix("open.") {
      command.command.perform()
    }
    await settle()

    #expect(fixture.opener.opened.count == hostile.count * 2)
    #expect(automation.executed.count == hostile.count)
    // Always the same reviewed constant, never a script that contains the title.
    #expect(automation.executed.allSatisfy { $0 == BrowserCaptureScript.safari })
    #expect(!BrowserCaptureScript.safari.source.contains("pwned"))
    #expect(!BrowserCaptureScript.safari.source.contains("Finder"))
  }

  @Test(arguments: [
    "javascript:alert(document.cookie)", "file:///etc/passwd", "data:text/html,<b>x</b>",
    "about:blank", "chrome://newtab/", "ftp://example.com/", "https://user:pw@example.com/",
    "https://good.com\\@evil.com/", "vbscript:x", "https://exa mple.com/",
  ])
  func refusesAnUnsafeUrl(url: String) async throws {
    let model = try fixture.model()
    // The answer is shaped exactly like a real page; only the URL is hostile.
    automation.showPage("https://example.com/", title: "ok")
    automation.answers[.safari] = .success("page\u{1F}\(url)\u{1F}Hostile\n")

    await save(model)

    #expect(model.library.bookmarks.isEmpty)
    #expect(fixture.store.saved.isEmpty)
    guard case .unsupportedPage = try #require(failure(model)) else {
      Issue.record("expected unsupportedPage, got \(String(describing: failure(model)))")
      return
    }
    #expect(fixture.opener.opened.isEmpty)
  }

  @Test func theUnsupportedMessageNamesTheRule() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "ok")
    automation.answers[.safari] = .success("page\u{1F}javascript:alert(1)\u{1F}x\n")
    await save(model)
    #expect(failure(model) == .unsupportedPage(.unsupportedScheme))
    #expect(failure(model)?.message == "Only http and https pages can be saved.")
  }

  // MARK: Choosing the browser

  @Test func noBrowserRunning() async throws {
    let model = try fixture.model()
    await save(model)
    #expect(failure(model) == .noBrowserRunning)
    #expect(automation.executed.isEmpty)
    #expect(automation.accessQueries.isEmpty)
  }

  @Test func theOnlyRunningBrowserIsUsedEvenWhenAnotherAppIsInFront() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t", in: .brave, isFront: false)
    await save(model)
    #expect(model.library.bookmarks.count == 1)
    #expect(automation.executed.map(\.browser) == [.brave])
  }

  @Test func severalBrowsersAndNoneInFrontIsAmbiguous() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t", in: .safari, isFront: false)
    automation.showPage("https://example.com/", title: "t", in: .chrome, isFront: false)
    await save(model)
    #expect(failure(model) == .ambiguous([.safari, .chrome]))
    #expect(automation.executed.isEmpty)
  }

  @Test func theBrowserChosenInSettingsWinsOverTheFrontOne() async throws {
    let model = try fixture.model()
    automation.showPage("https://front.example/", title: "front", in: .safari)
    automation.showPage("https://chosen.example/", title: "chosen", in: .arc, isFront: false)
    model.settings.values.browser = .arc

    await save(model)

    #expect(model.library.bookmarks.map(\.title) == ["chosen"])
    #expect(automation.executed.map(\.browser) == [.arc])
  }

  @Test func aChosenBrowserThatIsNotRunningIsNeverAskedAndNeverStarted() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t", in: .safari)
    model.settings.values.browser = .chrome

    await save(model)

    #expect(failure(model) == .browserNotRunning(.chrome))
    #expect(automation.executed.isEmpty)
    #expect(automation.accessQueries.isEmpty)
  }

  @Test func theBrowserQuitsBetweenTheCheckAndTheScript() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.answers[.safari] = .success("not-running\n")
    await save(model)
    #expect(failure(model) == .browserNotRunning(.safari))
    #expect(model.library.bookmarks.isEmpty)
  }

  @Test func aBrowserWithoutAWindow() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.answers[.safari] = .success("no-window\n")
    await save(model)
    #expect(failure(model) == .noWindow(.safari))
    #expect(model.library.bookmarks.isEmpty)
  }

  @Test func aTabWithoutAPage() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.answers[.safari] = .success("no-page\n")
    await save(model)
    #expect(failure(model) == .noPage(.safari))
    automation.answers[.safari] = .success("page\u{1F}\u{1F}Start page\n")
    await save(model)
    #expect(failure(model) == .noPage(.safari))
  }

  // MARK: Automation permission

  @Test func notAskedYetNeedsConnectAndNeverPrompts() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.access[.safari] = .undetermined

    await save(model)

    #expect(failure(model) == .needsConnection(.safari))
    #expect(automation.promptCount == 0)
    #expect(automation.executed.isEmpty)
    #expect(automation.accessQueries.allSatisfy { !$0.askingUser })
    #expect(model.connection == .needsConnection(.safari))
  }

  @Test func deniedAutomationIsReportedAndNothingRuns() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.access[.safari] = .denied

    await save(model)

    #expect(failure(model) == .automationDenied(.safari))
    #expect(model.connection == .denied(.safari))
    #expect(automation.executed.isEmpty)
    #expect(automation.promptCount == 0)
  }

  @Test func permissionRevokedBetweenTheCheckAndTheScript() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.answers[.safari] = .failure(.notAuthorized)
    await save(model)
    #expect(failure(model) == .automationDenied(.safari))
    #expect(model.connection == .denied(.safari))
  }

  @Test func connectAsksOnceThenSaveWorks() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "Page")
    automation.access[.safari] = .undetermined
    await save(model)
    #expect(automation.promptCount == 0)

    model.connect()
    await settle()

    #expect(automation.promptCount == 1)
    #expect(automation.accessQueries.contains { $0.askingUser })
    #expect(model.connection == .ready(.safari))
    #expect(model.captureState == .idle)

    await save(model)
    #expect(model.library.bookmarks.count == 1)
    #expect(automation.promptCount == 1)
  }

  @Test func theUserRefusingThePromptLeavesItDenied() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "Page")
    automation.access[.safari] = .undetermined
    automation.userGrantsAccess = false

    model.connect()
    await settle()

    #expect(model.connection == .denied(.safari))
    await save(model)
    #expect(failure(model) == .automationDenied(.safari))
    #expect(automation.executed.isEmpty)
  }

  @Test func connectOnADeniedBrowserOpensSystemSettingsInsteadOfPrompting() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "Page")
    automation.access[.safari] = .denied

    model.connect()
    await settle()

    #expect(fixture.opener.settingsOpened == 1)
    #expect(automation.promptCount == 0)
  }

  @Test func connectWithNoRunningBrowserDoesNotPrompt() async throws {
    let model = try fixture.model()
    model.connect()
    await settle()
    #expect(automation.accessQueries.isEmpty)
    #expect(model.connection == .noBrowser)
  }

  @Test func declaresAutomationAndNothingElse() throws {
    #expect(BookmarksPlugin.manifest.permissions == [.automation])
  }

  @Test func anOutOfDateMessageGoesWhenThePermissionIsGrantedInSystemSettings() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.access[.safari] = .denied
    await save(model)
    #expect(failure(model) == .automationDenied(.safari))

    automation.access[.safari] = .granted  // the user flipped the switch in System Settings
    model.refreshConnection()
    await settle()

    #expect(model.connection == .ready(.safari))
    #expect(model.captureState == .idle)
    // Another kind of failure is not a permission message and stays.
    automation.answers[.safari] = .success("no-window\n")
    await save(model)
    model.refreshConnection()
    await settle()
    #expect(failure(model) == .noWindow(.safari))
  }

  @Test func refreshingTheStateNeverPrompts() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "Page")
    automation.access[.safari] = .undetermined
    model.refreshConnection()
    await settle()
    #expect(model.connection == .needsConnection(.safari))
    automation.access[.safari] = .granted
    model.refreshConnection()
    await settle()
    #expect(model.connection == .ready(.safari))
    #expect(automation.promptCount == 0)
    #expect(automation.accessQueries.allSatisfy { !$0.askingUser })
  }

  // MARK: Script failures

  @Test(arguments: [
    (BrowserScriptFailure.notAuthorized, BookmarkFailure.automationDenied(.safari)),
    (.notRunning, .browserNotRunning(.safari)),
    (.notInstalled, .browserNotRunning(.safari)),
    (.timedOut, .timedOut(.safari)),
    (.outputTooLarge, .unreadableAnswer(.safari)),
    (.launchFailed, .scriptFailed(.safari)),
    (.failed(code: 7), .scriptFailed(.safari)),
  ])
  func mapsScriptFailures(script: BrowserScriptFailure, expected: BookmarkFailure) async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.answers[.safari] = .failure(script)
    await save(model)
    #expect(failure(model) == expected)
    #expect(model.library.bookmarks.isEmpty)
  }

  @Test(arguments: ["", "garbage", "page", "page\u{1F}https://example.com/", "no-window\u{1F}x"])
  func anUnreadableAnswerSavesNothing(answer: String) async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.answers[.safari] = .success(answer)
    await save(model)
    #expect(failure(model) == .unreadableAnswer(.safari))
    #expect(model.library.bookmarks.isEmpty)
  }

  @Test func everyFailureHasAMessageAndAShortOne() {
    let failures: [BookmarkFailure] = [
      .noBrowserRunning, .browserNotRunning(.arc), .ambiguous([.safari, .chrome]),
      .needsConnection(.brave), .automationDenied(.safari), .noWindow(.chrome), .noPage(.arc),
      .unsupportedPage(.malformed), .unsupportedPage(.tooLong), .timedOut(.safari),
      .unreadableAnswer(.safari), .scriptFailed(.safari), .libraryFull,
    ]
    for failure in failures {
      #expect(!failure.message.isEmpty)
      #expect(!failure.shortMessage.isEmpty)
      #expect(failure.shortMessage.count <= 28)
    }
  }

  // MARK: Concurrency

  @Test func aSecondRequestWhileSavingIsIgnored() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.holdsRuns = true

    model.saveCurrentTab()
    await settle()
    model.saveCurrentTab()
    model.saveCurrentTab()
    await settle()
    #expect(automation.executed.count == 1)
    #expect(model.captureState == .capturing)

    automation.releaseRun()
    await settle()
    #expect(model.library.bookmarks.count == 1)

    automation.holdsRuns = false
    model.saveCurrentTab()
    await settle()
    #expect(automation.executed.count == 2)
  }

  @Test func disablingWhileTheScriptRunsDropsTheResult() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.holdsRuns = true
    model.saveCurrentTab(origin: .palette)
    await settle()

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    automation.releaseRun()
    await settle()

    #expect(model.library.bookmarks.isEmpty)
    #expect(fixture.store.saved.isEmpty)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.commandKeys.isEmpty)
  }

  @Test func disablingWhileThePromptIsOpenDiscardsTheGrant() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/", title: "t")
    automation.access[.safari] = .undetermined
    automation.holdsPrompts = true
    model.connect()
    await settle()
    #expect(automation.promptCount == 1)

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    automation.answerPrompt()
    await settle()

    #expect(model.connection != .ready(.safari))
    #expect(fixture.store.saved.isEmpty)
  }

  @Test func aSaveFailingToPersistKeepsTheBookmarkAndSaysSo() async throws {
    let model = try fixture.model()
    automation.showPage("https://example.com/a", title: "a")
    fixture.store.failsToSave = true
    await save(model)
    #expect(model.library.bookmarks.count == 1)
    #expect(model.storageError != nil)

    fixture.store.failsToSave = false
    automation.showPage("https://example.com/b", title: "b")
    await save(model)
    #expect(model.storageError == nil)
    #expect(fixture.store.saved.last?.bookmarks.count == 2)
  }
}
