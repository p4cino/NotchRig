import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginLauncher

@MainActor
final class FakeSnippetStore: SnippetStore {
  var initialLoad = SnippetStoreLoad(library: LauncherSnippetLibrary())
  var saveError: (any Error)?
  private(set) var loadCalls = 0
  private(set) var savedLibraries: [LauncherSnippetLibrary] = []

  func load() -> SnippetStoreLoad {
    loadCalls += 1
    return initialLoad
  }

  func save(_ library: LauncherSnippetLibrary) throws {
    if let saveError {
      throw saveError
    }
    savedLibraries.append(library)
  }
}

@MainActor
final class FakeApplicationIndexProvider: ApplicationIndexProvider {
  var apps: [LauncherApplication] = []
  var loadHandler: (@MainActor () async -> [LauncherApplication])?
  private(set) var loadCalls = 0
  private(set) var cancelCalls = 0

  func loadApplications() async -> [LauncherApplication] {
    loadCalls += 1
    if let loadHandler {
      return await loadHandler()
    }
    return apps
  }

  func cancel() {
    cancelCalls += 1
  }
}

@MainActor
final class FakeFileSearchProvider: FileSearchProvider {
  struct QueryRecord: Equatable {
    let query: String
    let generation: UInt64
  }

  private(set) var startedQueries: [QueryRecord] = []
  private(set) var stopCalls = 0
  private var onResults: (@MainActor @Sendable (UInt64, [LauncherFileMatch], Bool) -> Void)?
  private var onStatus: (@MainActor @Sendable (UInt64, FileSearchStatus) -> Void)?

  func startSearch(
    query: String,
    generation: UInt64,
    onResults: @escaping @MainActor @Sendable (UInt64, [LauncherFileMatch], Bool) -> Void,
    onStatus: @escaping @MainActor @Sendable (UInt64, FileSearchStatus) -> Void
  ) {
    startedQueries.append(QueryRecord(query: query, generation: generation))
    self.onResults = onResults
    self.onStatus = onStatus
  }

  func stopSearch() {
    stopCalls += 1
  }

  /// Delivers results for an explicit generation (allowing tests to simulate stale callbacks).
  func emitResults(_ matches: [LauncherFileMatch], generation: UInt64, isFinal: Bool) {
    onResults?(generation, matches, isFinal)
  }

  func emitStatus(_ status: FileSearchStatus, generation: UInt64) {
    onStatus?(generation, status)
  }
}

@MainActor
final class FakeLauncherOpener: LauncherOpener {
  var appError: LauncherOpenError?
  var fileError: LauncherOpenError?
  var settingError: LauncherOpenError?
  var snippetError: LauncherOpenError?

  private(set) var openedApplications: [String] = []
  private(set) var openedFiles: [String] = []
  private(set) var openedSettings: [String] = []
  private(set) var copiedSnippets: [String] = []

  func openApplication(at path: String) -> Result<Void, LauncherOpenError> {
    if let appError { return .failure(appError) }
    openedApplications.append(path)
    return .success(())
  }

  func openFile(at path: String) -> Result<Void, LauncherOpenError> {
    if let fileError { return .failure(fileError) }
    openedFiles.append(path)
    return .success(())
  }

  func openSystemSetting(urlString: String) -> Result<Void, LauncherOpenError> {
    if let settingError { return .failure(settingError) }
    openedSettings.append(urlString)
    return .success(())
  }

  func copySnippet(_ body: String) -> Result<Void, LauncherOpenError> {
    if let snippetError { return .failure(snippetError) }
    copiedSnippets.append(body)
    return .success(())
  }
}

@MainActor
final class FakeLauncherPresenter: LauncherPresenter {
  private(set) var presentCalls = 0
  private(set) var dismissCalls = 0
  private(set) var lastHideFromScreenCapture: Bool?
  private(set) var isPresented = false

  func present(model: LauncherModel, hideFromScreenCapture: Bool) {
    presentCalls += 1
    lastHideFromScreenCapture = hideFromScreenCapture
    isPresented = true
  }

  func dismiss() {
    dismissCalls += 1
    isPresented = false
  }
}

@MainActor
final class FakeLauncherHotkeyRegistrar: LauncherHotkeyRegistrar {
  var isAvailable = true
  var registerResult: Result<Void, LauncherHotkeyError> = .success(())
  private(set) var registeredShortcuts: [LauncherShortcut] = []
  private(set) var unregisterCalls = 0
  private var triggerHandler: (@MainActor @Sendable () -> Void)?

  func register(
    _ shortcut: LauncherShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, LauncherHotkeyError> {
    registeredShortcuts.append(shortcut)
    if case .success = registerResult {
      triggerHandler = onTrigger
    }
    return registerResult
  }

  func unregister() {
    unregisterCalls += 1
    triggerHandler = nil
  }

  func trigger() {
    triggerHandler?()
  }
}

@MainActor
final class LauncherFixture {
  let snippetStore = FakeSnippetStore()
  let applicationIndex = FakeApplicationIndexProvider()
  let fileSearch = FakeFileSearchProvider()
  let opener = FakeLauncherOpener()
  let presenter = FakeLauncherPresenter()
  let hotkeyRegistrar = FakeLauncherHotkeyRegistrar()
  let store = InMemoryStore()
  let hub: NotchHub

  private var nextDate = Date(timeIntervalSinceReferenceDate: 1000)
  private var nextIDCounter = 1

  var id: PluginID { LauncherPlugin.manifest.id }

  init(configure: (LauncherFixture) -> Void = { _ in }) throws {
    hub = NotchHub(store: store)
    configure(self)
    try hub.plugins.register(LauncherPlugin.self) { [self] in
      LauncherPlugin(services: { [self] in
        LauncherServices(
          snippetStore: snippetStore,
          applicationIndex: applicationIndex,
          fileSearch: fileSearch,
          opener: opener,
          presenter: presenter,
          hotkeyRegistrar: hotkeyRegistrar,
          now: { [self] in
            defer { nextDate += 1 }
            return nextDate
          },
          makeID: { [self] in
            defer { nextIDCounter += 1 }
            return UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", nextIDCounter))!
          }
        )
      })
    }
  }

  func model() throws -> LauncherModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? LauncherPlugin)
    return try #require(plugin.model)
  }

  var commandKeys: [String] {
    hub.commands.search("").map(\.id.key).sorted()
  }

  func command(_ key: String) throws -> PluginCommand {
    try #require(hub.commands.search("").first { $0.id.key == key }?.command)
  }
}
