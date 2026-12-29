import Foundation
import NotchPluginSDK
import Observation

/// Coordinates instant search (apps, snippets, System Settings), progressive local file search,
/// snippet CRUD, Command Palette actions, floating panel presentation, and the opt-in hotkey.
///
/// Nothing scans the disk, runs a Spotlight query, prompts for permissions, or registers a global
/// hotkey at `start()` under default settings.
@Observable
@MainActor
public final class LauncherModel {
  public enum CommandKey {
    public static let openLauncher = "open-launcher"
    public static let addSnippet = "add-snippet"
  }

  public var query = "" {
    didSet {
      if query != oldValue {
        handleQueryChange()
      }
    }
  }

  public private(set) var results: [LauncherItem] = []
  public private(set) var selectedIndex = 0
  public private(set) var applications: [LauncherApplication] = []
  public private(set) var hasLoadedApplications = false
  public private(set) var isLoadingApplications = false
  public private(set) var fileMatches: [LauncherFileMatch] = []
  public private(set) var fileSearchStatus: FileSearchStatus = .idle
  public private(set) var snippetLibrary: LauncherSnippetLibrary
  public private(set) var recoveredFromDamage: Bool
  public private(set) var refusedSymbolicLink: Bool
  /// Set when the snippet file belongs to a newer build or is too large to read. Saving stays
  /// blocked so this build cannot overwrite data it cannot parse.
  public private(set) var isSnippetStorageReadOnly: Bool
  public private(set) var snippetError: String?
  public private(set) var statusMessage: String?
  public private(set) var hotkeyStatus: LauncherHotkeyStatus = .disabled
  public var isPresentingAddSnippet = false

  let settings: LauncherSettings

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: LauncherServices
  @ObservationIgnored private var appLoadTask: Task<Void, Never>?
  @ObservationIgnored private var fileSearchGeneration: UInt64 = 0
  @ObservationIgnored private var appLoadGeneration: UInt64 = 0
  @ObservationIgnored private var isStopped = false

  init(context: PluginContext, services: LauncherServices) {
    self.context = context
    self.services = services
    self.settings = LauncherSettings(context: context)
    let loaded = services.snippetStore.load()
    self.snippetLibrary = loaded.library
    self.recoveredFromDamage = loaded.recoveredFromDamage
    self.refusedSymbolicLink = loaded.refusedSymbolicLink
    self.isSnippetStorageReadOnly = loaded.isReadOnly

    if refusedSymbolicLink {
      snippetError = L10n.string("Snippet storage was refused because the path is a symbolic link.")
    } else if recoveredFromDamage {
      statusMessage = L10n.string("Corrupt snippet file was set aside as snippets.damaged.json.")
    } else if isSnippetStorageReadOnly {
      snippetError = L10n.string(
        "The snippet file was written by a newer version of Notch Hub. Saving is disabled so it is not overwritten."
      )
    }

    settings.onChange = { [weak self] next, previous in
      guard let self, !self.isStopped else { return }
      if next.isGlobalShortcutEnabled != previous.isGlobalShortcutEnabled {
        self.syncHotkey()
      }
    }

    // Register global hotkey only when the user explicitly opted in (default is OFF).
    if settings.values.isGlobalShortcutEnabled {
      syncHotkey()
    }
    recomputeResults(preserveSelection: false)
    publishCommands()
  }

  public var selectedItem: LauncherItem? {
    guard results.indices.contains(selectedIndex) else { return nil }
    return results[selectedIndex]
  }

  public var isGlobalShortcutAvailable: Bool {
    services.hotkeyRegistrar.isAvailable
  }

  public var isGlobalShortcutEnabled: Bool {
    settings.values.isGlobalShortcutEnabled
  }

  // MARK: Lifecycle

  /// Synchronously cancels queries, tasks, observers, panel, hotkey, and commands.
  public func stop() {
    guard !isStopped else { return }
    isStopped = true
    fileSearchGeneration &+= 1
    appLoadGeneration &+= 1
    settings.onChange = nil
    appLoadTask?.cancel()
    appLoadTask = nil
    services.applicationIndex.cancel()
    services.fileSearch.stopSearch()
    services.presenter.dismiss()
    services.hotkeyRegistrar.unregister()
    isLoadingApplications = false
    isPresentingAddSnippet = false
    fileMatches = []
    fileSearchStatus = .idle
    hotkeyStatus = .disabled
    results = []
    selectedIndex = 0
    context.setCommands([])
  }

  // MARK: Presentation & search

  /// Opens the floating launcher panel and lazily loads installed apps on first use.
  public func presentLauncher() {
    guard !isStopped, context.isActive else { return }
    isPresentingAddSnippet = false
    ensureApplicationsLoadedIfNeeded()
    recomputeResults(preserveSelection: false)
    services.presenter.present(
      model: self,
      hideFromScreenCapture: settings.values.hidePanelFromScreenCapture
    )
    if !trimmedQuery.isEmpty {
      startFileSearch(for: trimmedQuery)
    }
  }

  /// Opens the launcher focused on the Add Snippet form.
  public func presentAddSnippet() {
    guard !isStopped, context.isActive else { return }
    isPresentingAddSnippet = true
    services.presenter.present(
      model: self,
      hideFromScreenCapture: settings.values.hidePanelFromScreenCapture
    )
  }

  public func dismissLauncher() {
    isPresentingAddSnippet = false
    cancelFileSearch()
    services.presenter.dismiss()
  }

  /// Refreshes the application index on demand (never called during `start()`).
  public func refreshApplications() {
    guard !isStopped, context.isActive else { return }
    appLoadGeneration &+= 1
    let currentGeneration = appLoadGeneration
    appLoadTask?.cancel()
    services.applicationIndex.cancel()
    isLoadingApplications = true
    appLoadTask = context.run { [weak self] in
      guard let self else { return }
      let loaded = await self.services.applicationIndex.loadApplications()
      guard !self.isStopped, self.context.isActive, !Task.isCancelled,
        self.appLoadGeneration == currentGeneration
      else { return }
      self.applications = loaded
      self.hasLoadedApplications = true
      self.isLoadingApplications = false
      self.appLoadTask = nil
      self.recomputeResults(preserveSelection: true)
    }
  }

  /// Moves keyboard selection up or down, clamping cleanly within `results`.
  public func moveSelection(by delta: Int) {
    guard !results.isEmpty else {
      selectedIndex = 0
      return
    }
    let next = max(0, min(results.count - 1, selectedIndex + delta))
    selectedIndex = next
  }

  public func select(index: Int) {
    guard results.indices.contains(index) else { return }
    selectedIndex = index
  }

  @discardableResult
  public func activateSelected(dismissAfter: Bool = true) -> Bool {
    guard let item = selectedItem else { return false }
    return activate(item, dismissAfter: dismissAfter)
  }

  @discardableResult
  public func activate(_ item: LauncherItem, dismissAfter: Bool = true) -> Bool {
    guard !isStopped, context.isActive else { return false }
    let outcome: Result<Void, LauncherOpenError>
    switch item.payload {
    case .application(let path):
      outcome = services.opener.openApplication(at: path)
    case .file(let path):
      outcome = services.opener.openFile(at: path)
    case .systemSetting(let urlString):
      outcome = services.opener.openSystemSetting(urlString: urlString)
    case .snippet(_, let body):
      outcome = services.opener.copySnippet(body)
    }

    switch outcome {
    case .success:
      if case .snippet = item.payload {
        statusMessage = L10n.format("Copied snippet “%@” to clipboard.", item.title)
      } else {
        statusMessage = L10n.format("Opened %@.", item.title)
      }
      if dismissAfter {
        dismissLauncher()
      }
      return true
    case .failure(let error):
      statusMessage = error.userMessage
      return false
    }
  }

  // MARK: Snippets (PLG-UTIL-08)

  @discardableResult
  public func addSnippet(_ draft: LauncherSnippetDraft) -> Bool {
    guard !isStopped, context.isActive, !isSnippetStorageReadOnly else { return false }
    var nextLibrary = snippetLibrary
    do {
      try nextLibrary.add(draft, now: services.now(), id: services.makeID())
      try services.snippetStore.save(nextLibrary)
      snippetLibrary = nextLibrary
      snippetError = nil
      refusedSymbolicLink = false
      statusMessage = L10n.format("Saved snippet “%@”.", LauncherText.title(draft.title))
      isPresentingAddSnippet = false
      recomputeResults(preserveSelection: true)
      return true
    } catch let error as LauncherSnippetLibrary.Failure {
      snippetError = Self.message(for: error)
      return false
    } catch {
      snippetError = Self.storageErrorMessage(error)
      return false
    }
  }

  @discardableResult
  public func updateSnippet(_ id: LauncherSnippet.ID, with draft: LauncherSnippetDraft) -> Bool {
    guard !isStopped, context.isActive, !isSnippetStorageReadOnly else { return false }
    var nextLibrary = snippetLibrary
    do {
      try nextLibrary.update(id, with: draft, now: services.now())
      try services.snippetStore.save(nextLibrary)
      snippetLibrary = nextLibrary
      snippetError = nil
      refusedSymbolicLink = false
      statusMessage = L10n.format("Updated snippet “%@”.", LauncherText.title(draft.title))
      recomputeResults(preserveSelection: true)
      return true
    } catch let error as LauncherSnippetLibrary.Failure {
      snippetError = Self.message(for: error)
      return false
    } catch {
      snippetError = Self.storageErrorMessage(error)
      return false
    }
  }

  @discardableResult
  public func deleteSnippet(_ id: LauncherSnippet.ID) -> Bool {
    guard !isStopped, context.isActive, !isSnippetStorageReadOnly else { return false }
    var nextLibrary = snippetLibrary
    do {
      try nextLibrary.delete(id)
      try services.snippetStore.save(nextLibrary)
      snippetLibrary = nextLibrary
      snippetError = nil
      refusedSymbolicLink = false
      statusMessage = L10n.string("Deleted snippet.")
      recomputeResults(preserveSelection: true)
      return true
    } catch let error as LauncherSnippetLibrary.Failure {
      snippetError = Self.message(for: error)
      return false
    } catch {
      snippetError = Self.storageErrorMessage(error)
      return false
    }
  }

  @discardableResult
  public func copySnippet(_ id: LauncherSnippet.ID) -> Bool {
    guard !isStopped, context.isActive, let snippet = snippetLibrary.snippet(id) else {
      return false
    }
    return activate(snippet.asItem(), dismissAfter: false)
  }

  // MARK: Optional global shortcut

  public func setGlobalShortcutEnabled(_ enabled: Bool) {
    guard !isStopped, context.isActive else { return }
    settings.values.isGlobalShortcutEnabled = enabled
  }

  // MARK: Private

  private var trimmedQuery: String {
    LauncherText.query(query)
  }

  private func ensureApplicationsLoadedIfNeeded() {
    guard !hasLoadedApplications, !isLoadingApplications else { return }
    refreshApplications()
  }

  private func handleQueryChange() {
    guard !isStopped, context.isActive else { return }
    let trimmed = trimmedQuery
    if trimmed.isEmpty {
      cancelFileSearch()
      fileMatches = []
      fileSearchStatus = .idle
      recomputeResults(preserveSelection: false)
      return
    }
    ensureApplicationsLoadedIfNeeded()
    // Re-rank instant items (apps, snippets, settings) immediately before file matches arrive.
    fileMatches = []
    recomputeResults(preserveSelection: false)
    startFileSearch(for: trimmed)
  }

  private func startFileSearch(for trimmed: String) {
    fileSearchGeneration &+= 1
    let currentGeneration = fileSearchGeneration
    services.fileSearch.stopSearch()
    fileSearchStatus = .searching
    services.fileSearch.startSearch(
      query: trimmed,
      generation: currentGeneration,
      onResults: { [weak self] resultGeneration, matches, isFinal in
        guard let self, !self.isStopped, self.context.isActive,
          self.fileSearchGeneration == resultGeneration
        else { return }
        self.fileMatches = matches
        if isFinal, case .searching = self.fileSearchStatus {
          self.fileSearchStatus = .finished
        }
        self.recomputeResults(preserveSelection: true)
      },
      onStatus: { [weak self] statusGeneration, status in
        guard let self, !self.isStopped, self.context.isActive,
          self.fileSearchGeneration == statusGeneration
        else { return }
        self.fileSearchStatus = status
        if let message = status.message {
          self.statusMessage = message
        }
      }
    )
  }

  private func cancelFileSearch() {
    fileSearchGeneration &+= 1
    services.fileSearch.stopSearch()
    if case .searching = fileSearchStatus {
      fileSearchStatus = .idle
    }
  }

  private func recomputeResults(preserveSelection: Bool) {
    let previousID = preserveSelection ? selectedItem?.id : nil
    var pool: [LauncherItem] = []
    pool.reserveCapacity(
      applications.count + snippetLibrary.snippets.count + SystemSettingsCatalog.panes.count
        + fileMatches.count
    )
    pool.append(contentsOf: applications.map { $0.asItem() })
    pool.append(contentsOf: snippetLibrary.snippets.map { $0.asItem() })
    pool.append(contentsOf: SystemSettingsCatalog.asItems)
    pool.append(contentsOf: fileMatches.map { $0.asItem() })

    results = LauncherRanking.rank(items: pool, query: query)
    if let previousID, let matchingIndex = results.firstIndex(where: { $0.id == previousID }) {
      selectedIndex = matchingIndex
    } else if results.isEmpty {
      selectedIndex = 0
    } else {
      selectedIndex = min(selectedIndex, results.count - 1)
      if !preserveSelection {
        selectedIndex = 0
      }
    }
  }

  private func publishCommands() {
    context.setCommands([
      PluginCommand(
        key: CommandKey.openLauncher,
        title: L10n.string("Open Launcher"),
        keywords: ["search", "apps", "files", "settings", "snippets", "launch"],
        systemImage: "magnifyingglass"
      ) { [weak self] in
        self?.presentLauncher()
      },
      PluginCommand(
        key: CommandKey.addSnippet,
        title: L10n.string("Add Snippet…"),
        keywords: ["snippet", "text", "template", "clipboard"],
        systemImage: "text.badge.plus"
      ) { [weak self] in
        self?.presentAddSnippet()
      },
    ])
  }

  private func syncHotkey() {
    guard !isStopped, context.isActive else { return }
    guard settings.values.isGlobalShortcutEnabled else {
      services.hotkeyRegistrar.unregister()
      hotkeyStatus = .disabled
      return
    }
    guard services.hotkeyRegistrar.isAvailable else {
      hotkeyStatus = .unavailable
      return
    }
    let shortcut = LauncherShortcut.defaultShortcut
    switch services.hotkeyRegistrar.register(
      shortcut,
      onTrigger: { [weak self] in
        self?.presentLauncher()
      }
    ) {
    case .success:
      hotkeyStatus = .registered(shortcut)
    case .failure(.conflict(let osStatus)):
      hotkeyStatus = .conflict(shortcut, osStatus: osStatus)
    case .failure(.invalidShortcut), .failure(.unavailable):
      hotkeyStatus = .unavailable
    }
  }

  private static func message(for failure: LauncherSnippetLibrary.Failure) -> String {
    switch failure {
    case .invalidTitle: L10n.string("Enter a snippet title.")
    case .invalidBody: L10n.string("Enter snippet text.")
    case .libraryFull:
      L10n.format("Maximum snippet limit (%lld) reached.", LauncherSnippetLibrary.maximumSnippets)
    case .snippetNotFound: L10n.string("Snippet no longer exists.")
    }
  }

  private static func storageErrorMessage(_ error: any Error) -> String {
    if let storageError = error as? FileSnippetStore.StorageError {
      switch storageError {
      case .symbolicLink:
        return L10n.string("Refused to write snippets through a symbolic link.")
      case .newerVersion:
        return L10n.string("Snippet file was written by a newer version.")
      case .fileTooLarge:
        return L10n.string("Snippet file exceeds the size limit.")
      case .notRegularFile:
        return L10n.string("Snippet path is not a regular file.")
      }
    }
    return L10n.string("Could not save snippets.")
  }
}
