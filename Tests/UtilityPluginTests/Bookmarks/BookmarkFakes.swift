import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginBookmarks

/// A scripted browser world: which browsers run, what Automation allows, what each script prints.
@MainActor
final class FakeBrowserAutomation: BrowserAutomation {
  var running: [BookmarkBrowser] = []
  var frontmost: BookmarkBrowser?
  var access: [BookmarkBrowser: BrowserAutomationAccess] = [:]
  /// What the system prompt ends with when the user answers it.
  var userGrantsAccess = true
  var answers: [BookmarkBrowser: Result<String, BrowserScriptFailure>] = [:]

  private(set) var executed: [BrowserCaptureScript] = []
  private(set) var accessQueries: [(browser: BookmarkBrowser, askingUser: Bool)] = []
  private(set) var promptCount = 0

  /// While set, `run` waits until `releaseRun()` and then answers.
  var holdsRuns = false
  /// While set, a prompt waits until `answerPrompt()`.
  var holdsPrompts = false
  private var heldRun: CheckedContinuation<Void, any Error>?
  private var heldPrompt: CheckedContinuation<Void, Never>?

  func runningBrowsers() -> [BookmarkBrowser] { running }
  func frontmostBrowser() -> BookmarkBrowser? { frontmost }

  func automationAccess(for browser: BookmarkBrowser, askingUser: Bool) async
    -> BrowserAutomationAccess
  {
    accessQueries.append((browser, askingUser))
    let current = access[browser] ?? .undetermined
    guard askingUser, current == .undetermined else { return current }
    promptCount += 1
    if holdsPrompts {
      await withCheckedContinuation { heldPrompt = $0 }
    }
    let answer: BrowserAutomationAccess = userGrantsAccess ? .granted : .denied
    access[browser] = answer
    return answer
  }

  func run(_ script: BrowserCaptureScript) async throws -> String {
    executed.append(script)
    if holdsRuns {
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { heldRun = $0 }
      } onCancel: {
        Task { @MainActor in self.cancelHeldRun() }
      }
    }
    return try (answers[script.browser] ?? .success("no-window\n")).get()
  }

  func releaseRun() {
    heldRun?.resume()
    heldRun = nil
  }

  func answerPrompt() {
    heldPrompt?.resume()
    heldPrompt = nil
  }

  private func cancelHeldRun() {
    heldRun?.resume(throwing: CancellationError())
    heldRun = nil
  }

  /// A browser that runs, is allowed and shows `url`.
  func showPage(
    _ url: String,
    title: String,
    in browser: BookmarkBrowser = .safari,
    isFront: Bool = true
  ) {
    if !running.contains(browser) { running.append(browser) }
    if isFront { frontmost = browser }
    access[browser] = .granted
    answers[browser] = .success(Self.pageAnswer(url: url, title: title))
  }

  static func pageAnswer(url: String, title: String) -> String {
    "page\u{1F}\(url)\u{1F}\(title)\n"
  }
}

@MainActor
final class RecordingOpener: BookmarkOpener {
  private(set) var opened: [URL] = []
  private(set) var settingsOpened = 0
  var succeeds = true

  func open(_ url: URL) -> Bool {
    opened.append(url)
    return succeeds
  }

  func openAutomationSettings() { settingsOpened += 1 }
}

@MainActor
final class MemoryBookmarkStore: BookmarkStore {
  var initial = BookmarkStoreLoad(library: BookmarkLibrary())
  private(set) var saved: [BookmarkLibrary] = []
  var failsToSave = false

  struct Failure: Error {}

  func load() -> BookmarkStoreLoad { initial }

  func save(_ library: BookmarkLibrary) throws {
    if failsToSave { throw Failure() }
    saved.append(library)
  }
}

/// A hub with the plugin registered on fakes, and a manual clock.
@MainActor
final class BookmarksFixture {
  let clock = TestClock()
  let store = MemoryBookmarkStore()
  let automation = FakeBrowserAutomation()
  let opener = RecordingOpener()
  let hub = NotchRig(store: InMemoryStore())
  private var nextID = 1

  var id: PluginID { BookmarksPlugin.manifest.id }

  init(prepare: (BookmarksFixture) -> Void = { _ in }) throws {
    prepare(self)
    try hub.plugins.register(BookmarksPlugin.self) { [self] in
      BookmarksPlugin(services: { [self] in
        BookmarksServices(
          store: store,
          automation: automation,
          opener: opener,
          now: { [clock] in clock.now },
          makeID: { [self] in makeID() },
          sleep: { [clock] in try await clock.sleep($0) }
        )
      })
    }
    hub.plugins.setEnabled(true, for: id)
  }

  /// UUIDs 00000000-0000-0000-0000-000000000001, ...002, in order.
  func makeID() -> UUID {
    defer { nextID += 1 }
    return UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", nextID))!
  }

  func model() throws -> BookmarksModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? BookmarksPlugin)
    return try #require(plugin.model)
  }

  var commandKeys: [String] { hub.commands.search("").map(\.id.key).sorted() }

  func command(_ key: String) throws -> PluginCommand {
    try #require(hub.commands.search("").first { $0.id.key == key }?.command)
  }

  var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }
}
