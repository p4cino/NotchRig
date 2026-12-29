import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginLauncher

@MainActor
struct LauncherModelTests {
  private func settle() async {
    for _ in 0..<5 {
      await Task.yield()
    }
  }

  // MARK: Lifecycle & zero overhead

  @Test func startPerformsZeroScansQueriesPromptsOrHotkeyRegistration() throws {
    let fixture = try LauncherFixture()
    let model = try fixture.model()

    #expect(LauncherPlugin.manifest.isEnabledByDefault)
    #expect(LauncherPlugin.manifest.category == .productivity)
    #expect(LauncherPlugin.manifest.permissions.isEmpty)
    #expect(fixture.applicationIndex.loadCalls == 0)
    #expect(fixture.fileSearch.startedQueries.isEmpty)
    #expect(fixture.hotkeyRegistrar.registeredShortcuts.isEmpty)
    #expect(fixture.opener.openedApplications.isEmpty)
    #expect(fixture.opener.openedFiles.isEmpty)
    #expect(fixture.opener.openedSettings.isEmpty)
    #expect(fixture.opener.copiedSnippets.isEmpty)
    #expect(!model.hasLoadedApplications)
    #expect(model.hotkeyStatus == .disabled)
    #expect(
      fixture.commandKeys == [
        LauncherModel.CommandKey.addSnippet,
        LauncherModel.CommandKey.openLauncher,
      ]
    )
  }

  @Test func disabledPluginIsNeverConstructedAndHasZeroOverhead() throws {
    var factoryCalls = 0
    let hub = NotchHub(store: InMemoryStore())
    hub.settings.setEnabled(false, for: LauncherPlugin.manifest.id)
    try hub.plugins.register(LauncherPlugin.self) {
      factoryCalls += 1
      return LauncherPlugin(services: {
        fatalError("Disabled plugin services must not be created")
      })
    }
    #expect(factoryCalls == 0)
    #expect(hub.plugins.activePlugin(LauncherPlugin.manifest.id) == nil)
    #expect(hub.commands.search("").isEmpty)
  }

  @Test func stopSynchronouslyTearsDownEverythingAndIgnoresLateCallbacks() async throws {
    let fixture = try LauncherFixture { f in
      f.applicationIndex.apps = [
        LauncherApplication(name: "Notes", path: "/System/Applications/Notes.app")
      ]
    }
    let model = try fixture.model()
    model.setGlobalShortcutEnabled(true)
    #expect(fixture.hotkeyRegistrar.registeredShortcuts == [LauncherShortcut.defaultShortcut])

    model.presentLauncher()
    model.query = "notes"
    await settle()
    let queryGen = try #require(fixture.fileSearch.startedQueries.last?.generation)
    #expect(fixture.presenter.isPresented)

    let stopsBefore = fixture.fileSearch.stopCalls
    let cancelsBefore = fixture.applicationIndex.cancelCalls
    let unregistersBefore = fixture.hotkeyRegistrar.unregisterCalls

    fixture.hub.plugins.setEnabled(false, for: fixture.id)

    #expect(fixture.hub.plugins.activePlugin(fixture.id) == nil)
    #expect(fixture.commandKeys.isEmpty)
    #expect(fixture.applicationIndex.cancelCalls > cancelsBefore)
    #expect(fixture.fileSearch.stopCalls > stopsBefore)
    #expect(fixture.hotkeyRegistrar.unregisterCalls > unregistersBefore)
    #expect(!fixture.presenter.isPresented)

    // Late callbacks and post-stop calls must have zero effect.
    fixture.fileSearch.emitResults(
      [LauncherFileMatch(name: "late.txt", path: "/Users/me/late.txt")],
      generation: queryGen,
      isFinal: true
    )
    fixture.hotkeyRegistrar.trigger()
    model.presentLauncher()
    model.addSnippet(LauncherSnippetDraft(title: "Late", body: "Nope"))
    #expect(model.fileMatches.isEmpty)
    #expect(model.results.isEmpty)
    #expect(fixture.snippetStore.savedLibraries.isEmpty)
  }

  @Test func reEnablingPluginReloadsSnippets() throws {
    let fixture = try LauncherFixture()
    let model = try fixture.model()
    #expect(model.addSnippet(LauncherSnippetDraft(title: "Sig", body: "Best")))
    fixture.snippetStore.initialLoad = SnippetStoreLoad(library: model.snippetLibrary)

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)

    #expect(try fixture.model().snippetLibrary.snippets.map(\.title) == ["Sig"])
    #expect(fixture.applicationIndex.loadCalls == 0)
  }

  // MARK: Lazy app index, instant results & streaming file query lifecycle

  @Test func lazyLoadsAppsOnFirstSearchAndStreamsFileResultsDroppingStaleGenerations() async throws
  {
    let fixture = try LauncherFixture { f in
      f.applicationIndex.apps = [
        LauncherApplication(name: "Xcode", path: "/Applications/Xcode.app"),
        LauncherApplication(name: "Notes", path: "/System/Applications/Notes.app"),
      ]
    }
    let model = try fixture.model()
    #expect(fixture.applicationIndex.loadCalls == 0)

    model.query = "wi"
    // Instant System Settings match appears immediately before apps or files finish.
    #expect(model.results.contains { $0.kind == .systemSetting && $0.title == "Wi-Fi" })
    #expect(model.fileSearchStatus == .searching)
    await settle()
    #expect(fixture.applicationIndex.loadCalls == 1)
    #expect(model.hasLoadedApplications)

    let firstQueryGen = try #require(fixture.fileSearch.startedQueries.last?.generation)
    model.query = "report"
    let secondQueryGen = try #require(fixture.fileSearch.startedQueries.last?.generation)
    #expect(secondQueryGen != firstQueryGen)

    // Stale result from first generation is dropped.
    fixture.fileSearch.emitResults(
      [LauncherFileMatch(name: "stale-report.txt", path: "/Users/me/stale-report.txt")],
      generation: firstQueryGen,
      isFinal: true
    )
    #expect(model.fileMatches.isEmpty)

    // Fresh progressive results stream in and finish.
    fixture.fileSearch.emitResults(
      [LauncherFileMatch(name: "report-q1.pdf", path: "/Users/me/report-q1.pdf")],
      generation: secondQueryGen,
      isFinal: false
    )
    #expect(model.results.contains { $0.title == "report-q1.pdf" })
    #expect(model.fileSearchStatus == .searching)

    fixture.fileSearch.emitResults(
      [
        LauncherFileMatch(name: "report-q1.pdf", path: "/Users/me/report-q1.pdf"),
        LauncherFileMatch(name: "report-q2.pdf", path: "/Users/me/report-q2.pdf"),
      ],
      generation: secondQueryGen,
      isFinal: true
    )
    #expect(model.fileMatches.count == 2)
    #expect(model.fileSearchStatus == .finished)

    // Clearing the query cancels active file search and clears file matches.
    let stopsBeforeClear = fixture.fileSearch.stopCalls
    model.query = ""
    #expect(fixture.fileSearch.stopCalls > stopsBeforeClear)
    #expect(model.fileMatches.isEmpty)
    #expect(model.fileSearchStatus == .idle)
  }

  @Test func dismissLauncherCancelsActiveFileSearchAndDropsLateResults() throws {
    let fixture = try LauncherFixture()
    let model = try fixture.model()

    model.presentLauncher()
    model.query = "notes"
    let activeGen = try #require(fixture.fileSearch.startedQueries.last?.generation)
    #expect(fixture.presenter.isPresented)
    #expect(model.fileSearchStatus == .searching)

    let stopsBeforeDismiss = fixture.fileSearch.stopCalls
    model.dismissLauncher()

    #expect(!fixture.presenter.isPresented)
    #expect(!model.isPresentingAddSnippet)
    #expect(fixture.fileSearch.stopCalls > stopsBeforeDismiss)
    #expect(model.fileSearchStatus == .idle)

    fixture.fileSearch.emitResults(
      [LauncherFileMatch(name: "notes-after-close.txt", path: "/Users/me/notes-after-close.txt")],
      generation: activeGen,
      isFinal: true
    )
    #expect(model.fileMatches.isEmpty)
    #expect(model.fileSearchStatus == .idle)
  }

  // MARK: Activation, clipboard snippets & failure paths

  @Test func activatesItemsThroughInjectedOpenerAndCopiesSnippets() async throws {
    let fixture = try LauncherFixture { f in
      f.applicationIndex.apps = [
        LauncherApplication(
          name: "Safari", path: "/System/Volumes/Preboot/Cryptexes/App/Safari.app")
      ]
    }
    let model = try fixture.model()
    #expect(
      model.addSnippet(LauncherSnippetDraft(title: "Address", keyword: ";addr", body: "Warsaw")))

    model.presentLauncher()
    await settle()

    model.query = "safari"
    #expect(model.activateSelected(dismissAfter: true))
    #expect(
      fixture.opener.openedApplications == ["/System/Volumes/Preboot/Cryptexes/App/Safari.app"])
    #expect(!fixture.presenter.isPresented)

    model.presentLauncher()
    model.query = "wi-fi"
    #expect(model.activateSelected(dismissAfter: true))
    #expect(
      fixture.opener.openedSettings == [
        "x-apple.systempreferences:com.apple.wifi-settings-extension"
      ]
    )

    model.presentLauncher()
    model.query = ";addr"
    #expect(model.activateSelected(dismissAfter: true))
    #expect(fixture.opener.copiedSnippets == ["Warsaw"])
    #expect(model.statusMessage?.contains("Copied snippet") == true)

    let fileItem = LauncherFileMatch(name: "notes.md", path: "/Users/me/notes.md").asItem()
    #expect(model.activate(fileItem, dismissAfter: false))
    #expect(fixture.opener.openedFiles == ["/Users/me/notes.md"])
  }

  @Test func surfacesRestrictedFileSearchAndOpenerFailures() throws {
    let fixture = try LauncherFixture { f in
      f.opener.fileError = .failed("Access restricted by macOS.")
    }
    let model = try fixture.model()

    model.query = "tax"
    let gen = try #require(fixture.fileSearch.startedQueries.last?.generation)
    fixture.fileSearch.emitStatus(
      .restricted(message: "Spotlight search restricted for Documents."),
      generation: gen
    )
    #expect(
      model.fileSearchStatus
        == .restricted(message: "Spotlight search restricted for Documents."))
    #expect(model.statusMessage == "Spotlight search restricted for Documents.")

    let fileItem = LauncherFileMatch(name: "tax.pdf", path: "/Users/me/Documents/tax.pdf").asItem()
    #expect(!model.activate(fileItem, dismissAfter: true))
    #expect(model.statusMessage == "Access restricted by macOS.")
  }

  @Test func selectionNavigationClampsAndCommandsWork() throws {
    let fixture = try LauncherFixture()
    let model = try fixture.model()

    model.moveSelection(by: -10)
    #expect(model.selectedIndex == 0)
    model.moveSelection(by: 1000)
    #expect(model.selectedIndex == model.results.count - 1)

    try fixture.command(LauncherModel.CommandKey.openLauncher).perform()
    #expect(fixture.presenter.isPresented)
    #expect(!model.isPresentingAddSnippet)

    try fixture.command(LauncherModel.CommandKey.addSnippet).perform()
    #expect(fixture.presenter.isPresented)
    #expect(model.isPresentingAddSnippet)
  }

  @Test func optInHotkeyToggleHandlesConflictAndPersistsPreference() throws {
    let fixture = try LauncherFixture { f in
      f.hotkeyRegistrar.registerResult = .failure(.conflict(osStatus: -9868))
    }
    let model = try fixture.model()
    #expect(fixture.hotkeyRegistrar.registeredShortcuts.isEmpty)

    model.setGlobalShortcutEnabled(true)
    #expect(model.hotkeyStatus == .conflict(.defaultShortcut, osStatus: -9868))
    #expect(model.isGlobalShortcutEnabled)

    fixture.hotkeyRegistrar.registerResult = .success(())
    model.setGlobalShortcutEnabled(false)
    #expect(model.hotkeyStatus == .disabled)
    model.setGlobalShortcutEnabled(true)
    #expect(model.hotkeyStatus == .registered(.defaultShortcut))
    #expect(fixture.hotkeyRegistrar.registeredShortcuts.count == 2)

    fixture.hotkeyRegistrar.trigger()
    #expect(fixture.presenter.isPresented)
  }

  @Test func surfacesDamagedAndSymlinkSnippetStoreStatesAndSaveFailure() throws {
    let damagedFixture = try LauncherFixture { f in
      f.snippetStore.initialLoad = SnippetStoreLoad(
        library: LauncherSnippetLibrary(), recoveredFromDamage: true)
    }
    #expect(try damagedFixture.model().recoveredFromDamage)

    let symlinkFixture = try LauncherFixture { f in
      f.snippetStore.initialLoad = SnippetStoreLoad(
        library: LauncherSnippetLibrary(), refusedSymbolicLink: true)
      f.snippetStore.saveError = FileSnippetStore.StorageError.symbolicLink
    }
    let model = try symlinkFixture.model()
    #expect(model.refusedSymbolicLink)
    #expect(model.snippetError != nil)
    #expect(!model.addSnippet(LauncherSnippetDraft(title: "Test", body: "Text")))
    #expect(model.snippetError?.contains("symbolic link") == true)
  }
}
