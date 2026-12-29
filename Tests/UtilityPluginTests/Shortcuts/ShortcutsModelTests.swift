import Foundation
import NotchCore
import NotchPluginSDK
import Testing

@testable import PluginShortcuts

@Suite("Shortcuts validation, lazy loading, pins, Live Activity, and synchronous stop")
@MainActor
struct ShortcutsModelTests {
  @Test func validatesShortcutNamesAndParsesListOutput() {
    #expect((try? ValidatedShortcutName.validate("Morning Routine"))?.value == "Morning Routine")
    #expect((try? ValidatedShortcutName.validate("Włącz Światła ☀️"))?.value == "Włącz Światła ☀️")

    let invalid = [
      "",
      "   ",
      "bad\0name",
      "bad\nname",
      "bad\rname",
      "bad\u{0007}bell",
      "-flag",
      "--help",
      String(repeating: "x", count: ValidatedShortcutName.maxLength + 1),
    ]
    for candidate in invalid {
      #expect(
        (try? ValidatedShortcutName.validate(candidate)) == nil, "Expected invalid: \(candidate)")
    }

    let parsed = ValidatedShortcutName.parseListOutput("Alpha\r\nBeta\n\nAlpha\n-bad\nGamma\n")
    #expect(parsed == ["Alpha", "Beta", "Gamma"])

    // Collision-free palette keys even for shortcut named like built-in command.
    #expect(
      ValidatedShortcutName.commandKey(for: ShortcutsPlugin.CommandKey.refresh)
        != ShortcutsPlugin.CommandKey.refresh)
  }

  @Test func startNeverListsShortcutsAndOnViewAppearLoadsLazilyOnce() async throws {
    let fixture = try ShortcutsFixture()
    #expect(ShortcutsPlugin.manifest.permissions.isEmpty)
    #expect(!ShortcutsPlugin.manifest.isEnabledByDefault)
    #expect(ShortcutsPlugin.manifest.tabGroup == .tools)

    await fixture.runnerState.setListResult(.success(["Focus", "Backup"]))
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()
    await fixture.awaitIdle()

    #expect(await fixture.runnerState.listCallCount == 0)

    model.onViewAppear()
    await fixture.awaitIdle()
    #expect(await fixture.runnerState.listCallCount == 1)
    #expect(model.availableShortcuts == ["Focus", "Backup"])

    // Calling onViewAppear again does not trigger another list call.
    model.onViewAppear()
    await fixture.awaitIdle()
    #expect(await fixture.runnerState.listCallCount == 1)
  }

  @Test func failedListPreservesPersistedPinnedShortcuts() async throws {
    let id = ShortcutsPlugin.manifest.id
    let fixture = try ShortcutsFixture { store in
      try store.setValue(
        ["Daily Note", "bad\0pin", "Daily Note", "Focus"],
        forKey: "plugin.\(id).\(ShortcutsModel.pinnedPreferenceKey)"
      )
    }
    await fixture.runnerState.setListResult(
      .failure(ShortcutsListError.failed(exitCode: 1, stderr: "boom")))

    let model = try fixture.model()
    #expect(model.pinnedNames == ["Daily Note", "Focus"])

    model.refreshShortcuts()
    await fixture.awaitIdle()
    #expect(model.pinnedNames == ["Daily Note", "Focus"])
    #expect(model.lastStatus == .listFailed("boom"))
  }

  @Test func pinUnpinPersistsAndUpdatesCommandPalette() async throws {
    let fixture = try ShortcutsFixture()
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    let key = ValidatedShortcutName.commandKey(for: "Deploy")
    #expect(!fixture.commandKeys.contains(key))

    model.togglePin("Deploy")
    #expect(model.isPinned("Deploy"))
    #expect(fixture.commandKeys.contains(key))
    #expect(
      fixture.store.value([String].self, forKey: "plugin.\(fixture.id).pinnedShortcuts")
        == ["Deploy"])

    model.togglePin("Deploy")
    #expect(!model.isPinned("Deploy"))
    #expect(!fixture.commandKeys.contains(key))
  }

  @Test func transientLiveActivitySingleRunGuardAndCancel() async throws {
    let fixture = try ShortcutsFixture()
    await fixture.runnerState.setHoldsRun(true)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.runShortcut("Build App")
    await fixture.awaitIdle()

    #expect(model.runningShortcut == "Build App")
    #expect(fixture.activities.count == 1)
    #expect(fixture.activities.first?.title == "Build App")
    #expect(
      fixture.activities.first?.action?.commandKey == ShortcutsPlugin.CommandKey.cancelRunning)

    // Single-run guard prevents overlapping shortcut execution.
    model.runShortcut("Other")
    #expect(model.lastStatus == .busy(runningName: "Build App"))
    #expect(await fixture.runnerState.runCalls == ["Build App"])

    model.cancelRunning()
    #expect(fixture.runner.cancelAllCallCount == 1)
    #expect(model.runningShortcut == nil)
    #expect(fixture.activities.isEmpty)
    #expect(model.lastStatus == .cancelled(name: "Build App"))

    await fixture.runnerState.finishRun(with: .succeeded(output: "late"))
    await fixture.awaitIdle()
    #expect(model.lastStatus == .cancelled(name: "Build App"))
  }

  @Test func stopCallsCancelAllSynchronouslyAndEndsLiveActivity() async throws {
    let fixture = try ShortcutsFixture()
    await fixture.runnerState.setHoldsList(true)
    await fixture.runnerState.setHoldsRun(true)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.refreshShortcuts()
    model.runShortcut("Long Job")
    await fixture.awaitIdle()
    #expect(fixture.activities.count == 1)

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    // cancelAll() must have been called synchronously before disable returned.
    #expect(fixture.runner.cancelAllCallCount >= 1)
    #expect(model.runningShortcut == nil)
    #expect(fixture.activities.isEmpty)

    await fixture.runnerState.finishList(with: ["Late"])
    await fixture.runnerState.finishRun(with: .succeeded(output: "late"))
    await fixture.awaitIdle()
    #expect(model.availableShortcuts.isEmpty)
    #expect(model.lastStatus == nil)
  }

  @Test func cancelRunningDuringInFlightListResetsIsRefreshing() async throws {
    let fixture = try ShortcutsFixture()
    await fixture.runnerState.setHoldsList(true)
    await fixture.runnerState.setHoldsRun(true)
    let model = try fixture.model()

    // Start lazy refresh and a shortcut run concurrently.
    model.refreshShortcuts()
    model.runShortcut("Deploy")
    await fixture.awaitIdle()
    #expect(model.isRefreshing == true)
    #expect(model.runningShortcut == "Deploy")

    // Simulate ProcessShortcutsRunner.cancelAll() aborting the in-flight list with .cancelled.
    model.cancelRunning()
    await fixture.runnerState.cancelHeldListAsListError()
    await fixture.awaitIdle()

    #expect(model.isRefreshing == false)
    #expect(model.runningShortcut == nil)

    // Subsequent refresh must work cleanly.
    await fixture.runnerState.setHoldsList(false)
    await fixture.runnerState.setListResult(.success(["Recovered"]))
    model.refreshShortcuts()
    await fixture.awaitIdle()
    #expect(model.isRefreshing == false)
    #expect(model.availableShortcuts == ["Recovered"])
  }
}
