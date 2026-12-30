import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginNotchTerminal

@Suite("NotchTerminalModel")
@MainActor
struct NotchTerminalModelTests {
  @Test("Disabled plugin is never built and start() runs no command")
  func idleStartAndDisabled() throws {
    var built = 0
    let disabledHub = NotchRig(store: InMemoryStore())
    disabledHub.settings.setEnabled(false, for: NotchTerminalPlugin.manifest.id)
    try disabledHub.plugins.register(NotchTerminalPlugin.self) {
      NotchTerminalPlugin(services: {
        built += 1
        fatalError("services of a disabled plugin must not be built")
      })
    }
    #expect(built == 0)
    #expect(disabledHub.plugins.activePlugin(NotchTerminalPlugin.manifest.id) == nil)
    #expect(disabledHub.commands.search("").isEmpty)

    let fixture = try NotchTerminalFixture()
    #expect(fixture.runner.launchedSpecs.isEmpty)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.commandKeys == [NotchTerminalModel.CommandKey.runCommand])
  }

  @Test("Runs command, updates Live Activity, copies output, and clears history")
  func runCompleteCopyAndClear() async throws {
    let fixture = try NotchTerminalFixture()
    let model = try fixture.model()

    let error = model.runCommand("git status")
    #expect(error == nil)
    #expect(model.isRunning)
    #expect(fixture.activities.count == 1)
    #expect(
      fixture.activities.first?.action?.commandKey == NotchTerminalModel.CommandKey.stopCommand)

    let handle = try #require(fixture.runner.lastHandle)
    await fixture.clock.advance(by: 2)
    handle.finish(
      TerminalProcessResult(
        exitCode: 0, output: "clean\n", wasTruncated: false, wasCancelled: false, timedOut: false))
    await settle()

    #expect(fixture.activities.isEmpty)
    #expect(model.outputText == "clean\n")
    #expect(model.lastExitCode == 0)
    #expect(model.history.count == 1)
    // Output persistence is OFF by default.
    #expect(model.history.first?.outputPreview == nil)

    model.copyOutput()
    #expect(fixture.pasteboard.copied == ["clean\n"])

    model.clearHistory()
    #expect(model.history.isEmpty)
    #expect(model.outputText.isEmpty)
    #expect(fixture.historyStore.savedSnapshots.last?.isEmpty == true)
  }

  @Test("Timeout cancels process group gracefully via handle.cancel()")
  func timeoutCancelsProcess() async throws {
    let fixture = try NotchTerminalFixture()
    let model = try fixture.model()
    model.settings.values.timeoutSeconds = 10

    #expect(model.runCommand("git log") == nil)
    let handle = try #require(fixture.runner.lastHandle)
    await settle()
    #expect(fixture.clock.sleeperCount == 1)

    await fixture.clock.advance(by: 10)
    #expect(handle.cancelCalls == 1)
    #expect(model.lastTimedOut)

    handle.finish(
      TerminalProcessResult(
        exitCode: 143, output: "", wasTruncated: false, wasCancelled: true, timedOut: false))
    await settle()
    #expect(!model.isRunning)
    #expect(model.history.first?.timedOut == true)
  }

  @Test("stop() kills immediately with SIGKILL, dismisses panel, and ignores late completions")
  func stopKillsImmediatelyAndGuardsLateCallback() async throws {
    let fixture = try NotchTerminalFixture()
    let model = try fixture.model()

    model.presentCommandInput()
    #expect(fixture.presenter.presentCount == 1)
    #expect(fixture.presenter.lastHideFromScreenCapture == true)

    #expect(model.runCommand("git status") == nil)
    let handle = try #require(fixture.runner.lastHandle)

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    #expect(handle.killCalls == 1)
    #expect(fixture.presenter.dismissCount == 1)
    #expect(fixture.activities.isEmpty)
    #expect(fixture.commandKeys.isEmpty)

    handle.finish(
      TerminalProcessResult(
        exitCode: 0, output: "late", wasTruncated: false, wasCancelled: false, timedOut: false))
    await settle()
    #expect(fixture.historyStore.savedSnapshots.isEmpty)
  }

  @Test("Refuses pinned/history re-run when Shell Mode disagrees with saved mode")
  func shellModeMismatchRefused() throws {
    let fixture = try NotchTerminalFixture()
    let model = try fixture.model()

    model.pinCommand("echo a; echo b", usedShellMode: false)
    let pinned = try #require(model.settings.values.pinnedCommands.first)

    model.settings.values.shellModeEnabled = true
    let err = model.runPinned(pinned)
    #expect(err != nil)
    #expect(fixture.runner.launchedSpecs.isEmpty)
  }

  @Test("Strips stored output previews when saveOutputInHistory is turned off")
  func disablingOutputPersistenceStripsExistingPreviews() async throws {
    let fixture = try NotchTerminalFixture()
    let model = try fixture.model()
    model.settings.values.saveOutputInHistory = true

    #expect(model.runCommand("git status") == nil)
    let handle = try #require(fixture.runner.lastHandle)
    handle.finish(
      TerminalProcessResult(
        exitCode: 0, output: "secret-line", wasTruncated: false, wasCancelled: false,
        timedOut: false))
    await settle()
    #expect(!model.isRunning)
    #expect(model.history.first?.outputPreview == "secret-line")

    model.settings.values.saveOutputInHistory = false
    #expect(model.history.first?.outputPreview == nil)
  }
}
