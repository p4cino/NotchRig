import Foundation
import NotchPluginSDK
import Observation

/// What the model needs from the system. The plugin's macOS initializer builds the real ones;
/// tests pass fakes and a manual clock.
struct BookmarksServices {
  var store: any BookmarkStore
  var automation: any BrowserAutomation
  var opener: any BookmarkOpener
  var now: @MainActor () -> Date
  var makeID: @MainActor () -> UUID
  var sleep: @MainActor (TimeInterval) async throws -> Void
}

/// Saves the active browser tab, organizes bookmarks and offers them to the Command Palette.
///
/// Nothing runs by itself. There is no observer and no timer: a task exists only while a save, a
/// Connect or a status check the user asked for is in progress, plus one short sleep that ends a
/// feedback notice. Permission is requested only by `connect()`.
@Observable
@MainActor
final class BookmarksModel {
  /// How many bookmarks the Command Palette lists. The palette shows every command when its query
  /// is empty and filters by title and keywords, so this keeps other plugins' commands in sight.
  static let paletteBookmarkLimit = 20
  static let feedbackDuration: TimeInterval = 4
  static let feedbackKey = "bookmarks.feedback"

  enum Origin: Sendable {
    case view
    case palette
  }

  /// Whether "save the current tab" would work right now.
  enum Connection: Equatable {
    case unknown
    case ready(BookmarkBrowser)
    case needsConnection(BookmarkBrowser)
    case denied(BookmarkBrowser)
    case notRunning(BookmarkBrowser)
    case noBrowser
    case ambiguous([BookmarkBrowser])
  }

  enum CaptureState: Equatable {
    case idle
    case capturing
    case saved(title: String, browser: BookmarkBrowser, isNew: Bool)
    case failed(BookmarkFailure)
  }

  enum FolderFilter: Hashable {
    case all
    case unfiled
    case folder(BookmarkFolder.ID)
  }

  private(set) var library: BookmarkLibrary
  private(set) var captureState = CaptureState.idle
  private(set) var connection = Connection.unknown
  /// Set while the library could not be written. The change stays in memory.
  private(set) var storageError: String?
  /// The file on disk could not be read at start; it was set aside and the library began empty.
  private(set) var recoveredFromDamage: Bool
  private(set) var openFailure: String?
  private(set) var results: [Bookmark] = []

  var searchQuery = "" {
    didSet { if searchQuery != oldValue { updateResults() } }
  }
  var folderFilter = FolderFilter.all {
    didSet { if folderFilter != oldValue { updateResults() } }
  }

  let settings: BookmarksSettings

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: BookmarksServices
  @ObservationIgnored private var index: BookmarkSearchIndex
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var captureTask: Task<Void, Never>?
  @ObservationIgnored private var connectTask: Task<Void, Never>?
  @ObservationIgnored private var connectionTask: Task<Void, Never>?
  @ObservationIgnored private var feedbackTask: Task<Void, Never>?

  init(context: PluginContext, services: BookmarksServices) {
    self.context = context
    self.services = services
    settings = BookmarksSettings(context: context)
    let loaded = services.store.load()
    library = loaded.library
    recoveredFromDamage = loaded.recoveredFromDamage
    index = BookmarkSearchIndex(loaded.library.bookmarks)
    updateResults()
    refreshCommands()
  }

  /// Synchronous. Cancels every task, ends the notice and makes late results harmless.
  func stop() {
    isStopped = true
    for task in [captureTask, connectTask, connectionTask, feedbackTask] {
      task?.cancel()
    }
    (captureTask, connectTask, connectionTask, feedbackTask) = (nil, nil, nil, nil)
    context.endActivity(key: Self.feedbackKey)
  }

  // MARK: Saving the active tab

  /// Reads the active tab of the chosen browser and saves it. Ignored while a save is running.
  func saveCurrentTab(origin: Origin = .view) {
    guard !isStopped, captureTask == nil else { return }
    captureState = .capturing
    captureTask = context.run { [weak self] in
      await self?.performCapture(origin: origin)
    }
  }

  private struct Saved {
    let outcome: BookmarkLibrary.SaveOutcome
    let browser: BookmarkBrowser
  }

  private func performCapture(origin: Origin) async {
    let result = await capture()
    guard !isStopped, !Task.isCancelled else { return }
    captureTask = nil
    switch result {
    case nil:
      captureState = .idle
    case .success(let saved):
      captureState = .saved(
        title: saved.outcome.bookmark.title, browser: saved.browser, isNew: saved.outcome.isNew)
      if origin == .palette {
        announce(
          title: saved.outcome.isNew
            ? L10n.string("Saved to Bookmarks") : L10n.string("Bookmark updated"),
          systemImage: "bookmark.fill",
          text: saved.outcome.bookmark.title,
          action: nil
        )
      }
    case .failure(let failure):
      captureState = .failed(failure)
      updateConnection(after: failure)
      refreshCommands()
      if origin == .palette {
        announce(
          title: L10n.string("Bookmarks"),
          systemImage: "exclamationmark.triangle",
          text: failure.shortMessage,
          action: failure.isMissingConnection
            ? LiveActivity.Action(
              title: L10n.string("Connect"), commandKey: BookmarksPlugin.CommandKey.connect)
            : nil
        )
      }
    }
  }

  /// `nil` when the task was cancelled or the plugin stopped: nothing is reported then.
  private func capture() async -> Result<Saved, BookmarkFailure>? {
    let automation = services.automation
    let browser: BookmarkBrowser
    switch resolveTarget() {
    case .browser(let chosen): browser = chosen
    case .noBrowserRunning: return .failure(.noBrowserRunning)
    case .notRunning(let chosen): return .failure(.browserNotRunning(chosen))
    case .ambiguous(let running): return .failure(.ambiguous(running))
    }

    // Only a running browser reaches this point, so the question never targets an app that is
    // not there.
    let access = await automation.automationAccess(for: browser, askingUser: false)
    guard isAlive else { return nil }
    switch access {
    case .denied: return .failure(.automationDenied(browser))
    case .undetermined: return .failure(.needsConnection(browser))
    case .granted: break
    }

    let answer: String
    do {
      answer = try await automation.run(.script(for: browser))
    } catch let failure as BrowserScriptFailure {
      return isAlive ? .failure(Self.failure(for: failure, browser: browser)) : nil
    } catch {
      return isAlive && !(error is CancellationError) ? .failure(.scriptFailed(browser)) : nil
    }
    guard isAlive else { return nil }

    let reading: BrowserCaptureScript.Reading
    do {
      reading = try BrowserCaptureScript.parse(answer)
    } catch {
      return .failure(.unreadableAnswer(browser))
    }
    switch reading {
    case .notRunning: return .failure(.browserNotRunning(browser))
    case .noWindow: return .failure(.noWindow(browser))
    case .noPage: return .failure(.noPage(browser))
    case .page(let url, let title):
      let page: BookmarkURL
      do {
        page = try BookmarkURL.validate(url)
      } catch {
        return .failure(.unsupportedPage(error))
      }
      do {
        let outcome = try mutate { library throws(BookmarkLibrary.Failure) in
          try library.save(page, title: title, now: services.now(), id: services.makeID())
        }
        return .success(Saved(outcome: outcome, browser: browser))
      } catch {
        return .failure(.libraryFull)
      }
    }
  }

  private static func failure(
    for failure: BrowserScriptFailure,
    browser: BookmarkBrowser
  ) -> BookmarkFailure {
    switch failure {
    case .notAuthorized: .automationDenied(browser)
    case .notRunning, .notInstalled: .browserNotRunning(browser)
    case .timedOut: .timedOut(browser)
    case .outputTooLarge: .unreadableAnswer(browser)
    case .launchFailed, .failed: .scriptFailed(browser)
    }
  }

  private var isAlive: Bool { !isStopped && !Task.isCancelled }

  // MARK: Browser and permission

  private func resolveTarget() -> BrowserSelection {
    BrowserSelection.resolve(
      preference: settings.values.browser,
      frontmost: services.automation.frontmostBrowser(),
      running: services.automation.runningBrowsers()
    )
  }

  /// Reads the state again without prompting. Call it when the tab or settings appear.
  func refreshConnection() {
    guard !isStopped else { return }
    connectionTask?.cancel()
    connectionTask = context.run { [weak self] in
      await self?.updateConnection()
    }
  }

  private func updateConnection() async {
    switch resolveTarget() {
    case .noBrowserRunning:
      connection = .noBrowser
    case .notRunning(let browser):
      connection = .notRunning(browser)
    case .ambiguous(let running):
      connection = .ambiguous(running)
    case .browser(let browser):
      let access = await services.automation.automationAccess(for: browser, askingUser: false)
      guard isAlive else { return }
      switch access {
      case .granted:
        connection = .ready(browser)
        clearConnectionFailure()
      case .denied: connection = .denied(browser)
      case .undetermined: connection = .needsConnection(browser)
      }
    }
  }

  /// Once the browser can be read, a "not allowed" message from an earlier save is out of date.
  private func clearConnectionFailure() {
    guard case .failed(let failure) = captureState, failure.isConnectionProblem else { return }
    captureState = .idle
    refreshCommands()
  }

  private func updateConnection(after failure: BookmarkFailure) {
    switch failure {
    case .needsConnection(let browser): connection = .needsConnection(browser)
    case .automationDenied(let browser): connection = .denied(browser)
    case .noBrowserRunning: connection = .noBrowser
    case .browserNotRunning(let browser): connection = .notRunning(browser)
    case .ambiguous(let running): connection = .ambiguous(running)
    default: break
    }
  }

  /// The Connect button: asks macOS for permission to control the chosen browser, or opens System
  /// Settings if the user already refused (macOS never asks twice). The only place a prompt starts.
  func connect(origin: Origin = .view) {
    guard !isStopped, connectTask == nil else { return }
    connectTask = context.run { [weak self] in
      await self?.performConnect(origin: origin)
    }
  }

  private func performConnect(origin: Origin) async {
    defer { if !isStopped { connectTask = nil } }
    guard case .browser(let browser) = resolveTarget() else {
      await updateConnection()
      return
    }
    let automation = services.automation
    switch await automation.automationAccess(for: browser, askingUser: false) {
    case .denied:
      if isAlive { services.opener.openAutomationSettings() }
    case .undetermined:
      // The result is read back below, so an error or a refusal needs no handling here.
      _ = try? await context.requestAccess(to: .automation) {
        await automation.automationAccess(for: browser, askingUser: true) == .granted
      }
    case .granted:
      break
    }
    guard isAlive else { return }
    await updateConnection()
    guard isAlive else { return }
    if case .ready = connection {
      clearConnectionFailure()
    }
    // A connect from the palette closes the palette, so say how it ended.
    guard origin == .palette else { return }
    switch connection {
    case .ready:
      announce(
        title: L10n.string("Bookmarks"), systemImage: "checkmark.circle",
        text: L10n.string("Allowed. Save the tab again."),
        action: nil)
    case .denied:
      announce(
        title: L10n.string("Bookmarks"), systemImage: "exclamationmark.triangle",
        text: L10n.string("Automation is off"),
        action: nil)
    default:
      break
    }
  }

  // MARK: Searching and opening

  private func updateResults() {
    let byID = Dictionary(library.bookmarks.map { ($0.id, $0) }) { first, _ in first }
    results = index.search(searchQuery).compactMap { byID[$0] }.filter { matchesFolder($0) }
  }

  private func matchesFolder(_ bookmark: Bookmark) -> Bool {
    switch folderFilter {
    case .all: true
    case .unfiled: bookmark.folderID == nil
    case .folder(let id): bookmark.folderID == id
    }
  }

  /// Opens the bookmark in the default browser. Refuses a URL that is no longer safe.
  func open(_ bookmark: Bookmark) {
    openFailure = nil
    guard let page = try? BookmarkURL.validate(bookmark.url) else {
      openFailure = L10n.string("This bookmark is not a web page that can be opened.")
      return
    }
    if !services.opener.open(page.url) {
      openFailure = L10n.string("Could not open the page.")
    }
  }

  func open(id: Bookmark.ID) {
    guard let bookmark = library.bookmark(id) else { return }
    open(bookmark)
  }

  // MARK: Organizing

  func update(_ id: Bookmark.ID, with edit: BookmarkEdit) throws(BookmarkLibrary.Failure) {
    try mutate { library throws(BookmarkLibrary.Failure) in
      try library.update(id, with: edit, now: services.now())
    }
  }

  func deleteBookmark(_ id: Bookmark.ID) throws(BookmarkLibrary.Failure) {
    try mutate { library throws(BookmarkLibrary.Failure) in try library.deleteBookmark(id) }
  }

  @discardableResult
  func addFolder(named name: String) throws(BookmarkLibrary.Failure) -> BookmarkFolder {
    try mutate { library throws(BookmarkLibrary.Failure) in
      try library.addFolder(named: name, id: services.makeID())
    }
  }

  func renameFolder(_ id: BookmarkFolder.ID, to name: String) throws(BookmarkLibrary.Failure) {
    try mutate { library throws(BookmarkLibrary.Failure) in try library.renameFolder(id, to: name) }
  }

  func deleteFolder(_ id: BookmarkFolder.ID) throws(BookmarkLibrary.Failure) {
    try mutate { library throws(BookmarkLibrary.Failure) in try library.deleteFolder(id) }
    if folderFilter == .folder(id) {
      folderFilter = .all
    }
  }

  /// Applies a change to a copy, so a failed rule leaves the library as it was, then saves.
  private func mutate<Value>(
    _ change: (inout BookmarkLibrary) throws(BookmarkLibrary.Failure) -> Value
  ) throws(BookmarkLibrary.Failure) -> Value {
    var copy = library
    let value = try change(&copy)
    library = copy
    index = BookmarkSearchIndex(copy.bookmarks)
    updateResults()
    refreshCommands()
    persist()
    return value
  }

  private func persist() {
    do {
      try services.store.save(library)
      storageError = nil
    } catch {
      storageError = L10n.string("Could not save the bookmarks. Changes are kept until you quit.")
    }
  }

  // MARK: Command Palette

  private func refreshCommands() {
    var commands = [
      PluginCommand(
        key: BookmarksPlugin.CommandKey.saveCurrentTab,
        title: L10n.string("Save Current Tab to Bookmarks"),
        keywords: ["bookmark", "save", "tab", "page", "browser", "url", "link"],
        systemImage: "bookmark"
      ) { [weak self] in
        self?.saveCurrentTab(origin: .palette)
      }
    ]
    if case .failed(let failure) = captureState, case .needsConnection(let browser) = failure {
      commands.append(
        PluginCommand(
          key: BookmarksPlugin.CommandKey.connect,
          title: L10n.format("Connect Bookmarks to %@", browser.displayName),
          keywords: ["bookmark", "allow", "automation", "permission"],
          systemImage: "lock.open"
        ) { [weak self] in
          self?.connect(origin: .palette)
        })
    }
    for bookmark in library.bookmarks.prefix(Self.paletteBookmarkLimit) {
      let id = bookmark.id
      commands.append(
        PluginCommand(
          key: BookmarksPlugin.CommandKey.bookmarkPrefix + id.uuidString,
          title: bookmark.title,
          keywords: keywords(for: bookmark),
          systemImage: "bookmark.fill"
        ) { [weak self] in
          self?.open(id: id)
        })
    }
    context.setCommands(commands)
  }

  /// What the palette can match besides the title: it compares words by prefix.
  private func keywords(for bookmark: Bookmark) -> [String] {
    var keywords = ["bookmark"] + bookmark.tags
    if let folderID = bookmark.folderID, let folder = library.folder(folderID) {
      keywords.append(folder.name)
    }
    keywords += BookmarkText.words(in: bookmark.url).prefix(30)
    keywords += BookmarkText.words(in: bookmark.note).prefix(20)
    return keywords
  }

  // MARK: Feedback

  /// One short Live Activity, for a save started from the palette, which closes before the result
  /// is known. It ends by itself.
  private func announce(
    title: String,
    systemImage: String,
    text: String,
    action: LiveActivity.Action?
  ) {
    context.publish(
      LiveActivity(
        key: Self.feedbackKey,
        title: title,
        systemImage: systemImage,
        content: .text(text),
        priority: .timeSensitive,
        action: action
      ))
    feedbackTask?.cancel()
    feedbackTask = context.run { [weak self, sleep = services.sleep] in
      do {
        try await sleep(Self.feedbackDuration)
      } catch {
        return
      }
      guard let self, isAlive else { return }
      context.endActivity(key: Self.feedbackKey)
      feedbackTask = nil
    }
  }
}

extension BookmarkFailure {
  fileprivate var isMissingConnection: Bool {
    if case .needsConnection = self { return true }
    return false
  }

  fileprivate var isConnectionProblem: Bool {
    switch self {
    case .needsConnection, .automationDenied: true
    default: false
    }
  }
}
