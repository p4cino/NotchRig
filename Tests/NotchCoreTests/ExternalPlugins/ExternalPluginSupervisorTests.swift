import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@Suite("ExternalPluginSupervisor")
@MainActor
struct ExternalPluginSupervisorTests {
  private final class FakeProcess: ExternalPluginProcess, Sendable {
    private let sentStorage = Mutex<[ExternalPluginHostMessage]>([])
    private let terminatedStorage = Mutex(false)
    let onEvent: @MainActor @Sendable (ExternalPluginProcessEvent) -> Void

    init(onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void) {
      self.onEvent = onEvent
    }

    var sentMessages: [ExternalPluginHostMessage] {
      sentStorage.withLock { $0 }
    }

    var wasTerminated: Bool {
      terminatedStorage.withLock { $0 }
    }

    @discardableResult
    func send(_ message: ExternalPluginHostMessage) -> Bool {
      if wasTerminated { return false }
      sentStorage.withLock { $0.append(message) }
      return true
    }

    func terminate() {
      terminatedStorage.withLock { $0 = true }
    }

    @MainActor
    func emit(_ event: ExternalPluginProcessEvent) {
      onEvent(event)
    }

    @MainActor
    func emitJSON(_ message: ExternalPluginMessage) throws {
      let line = try ExternalPluginWireCodec.encodePluginMessage(message)
      emit(.line(line))
    }
  }

  @MainActor
  private final class FakeProcessHost: ExternalPluginProcessHost {
    private(set) var launched: [(plugin: DiscoveredExternalPlugin, process: FakeProcess)] = []

    func launch(
      plugin: DiscoveredExternalPlugin,
      pluginsDirectory: URL?,
      onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
    ) -> (any ExternalPluginProcess)? {
      let process = FakeProcess(onEvent: onEvent)
      launched.append((plugin, process))
      return process
    }
  }

  private struct Harness {
    let folder: TemporaryFolder
    let pluginsURL: URL
    let store: InMemoryStore
    let hub: NotchRig
    let processHost: FakeProcessHost
    let supervisor: ExternalPluginSupervisor
    let trustStore: ExternalPluginTrustStore
  }

  private func writeBundle(
    in folder: TemporaryFolder,
    folderName: String = "Demo.notchplugin",
    id: String = "com.example.demo",
    category: String = "developer",
    body: String = "#!/bin/sh\n"
  ) throws {
    let manifest = """
      {
        "id": "\(id)",
        "name": "Demo Plugin",
        "shortName": "Demo",
        "summary": "Demo external plugin",
        "category": "\(category)",
        "systemImage": "sparkles",
        "version": "1.0.0",
        "sdkVersion": "1.0.0",
        "executable": "run.sh",
        "permissions": []
      }
      """
    try folder.write(manifest, to: "plugins/\(folderName)/manifest.json")
    try folder.write(body, to: "plugins/\(folderName)/run.sh", isExecutable: true)
  }

  private func makeHarness(
    reservedIDs: Set<PluginID> = [],
    sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in
      try await Task.sleep(for: .seconds(60))
    }
  ) throws -> Harness {
    let folder = try TemporaryFolder()
    let pluginsURL = folder.url.appending(path: "plugins", directoryHint: .isDirectory)
    let store = InMemoryStore()
    let processHost = FakeProcessHost()
    let hub = NotchRig(store: store, externalPluginProcessHost: processHost)
    let trustStore = ExternalPluginTrustStore(store: store)
    let supervisor = ExternalPluginSupervisor(
      pluginsDirectory: pluginsURL,
      trustStore: trustStore,
      processHost: processHost,
      activities: hub.activities,
      commands: hub.commands,
      store: store,
      currentSDKVersion: NotchPluginSDKVersion(major: 1, minor: 2, patch: 0),
      handshakeTimeout: .seconds(5),
      sleep: sleep,
      reservedIDsProvider: { reservedIDs }
    )
    return Harness(
      folder: folder,
      pluginsURL: pluginsURL,
      store: store,
      hub: hub,
      processHost: processHost,
      supervisor: supervisor,
      trustStore: trustStore
    )
  }

  @Test("Zero processes spawn when plugins are untrusted or disabled")
  func zeroSpawnsWhenUntrustedOrDisabled() throws {
    let harness = try makeHarness()
    try writeBundle(in: harness.folder)

    harness.supervisor.startTrustedPlugins()
    #expect(harness.processHost.launched.isEmpty)
    #expect(harness.supervisor.discovered.count == 1)
    let plugin = try #require(harness.supervisor.discovered.first)

    // Trying to enable without trust must fail and not launch.
    #expect(!harness.supervisor.setEnabled(true, for: plugin.id))
    #expect(harness.processHost.launched.isEmpty)

    // Trust then disable, then startTrustedPlugins should still spawn zero processes.
    harness.trustStore.trustAndEnable(
      pluginID: plugin.id, executableSHA256: plugin.executableSHA256)
    harness.trustStore.setEnabled(false, for: plugin.id, currentSHA256: plugin.executableSHA256)
    harness.supervisor.startTrustedPlugins()
    #expect(harness.processHost.launched.isEmpty)
  }

  @Test("Handshake timeout terminates process and marks failed")
  func handshakeTimeoutKillsProcess() async throws {
    let sleepFired = Mutex<CheckedContinuation<Void, Never>?>(nil)
    let harness = try makeHarness(sleep: { _ in
      await withCheckedContinuation { continuation in
        sleepFired.withLock { $0 = continuation }
      }
    })
    try writeBundle(in: harness.folder)
    harness.supervisor.rescan()
    let plugin = try #require(harness.supervisor.discovered.first)
    let id = plugin.id

    #expect(harness.supervisor.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))
    let proc = try #require(harness.processHost.launched.first?.process)
    #expect(harness.supervisor.runtimeStates[id] == .starting)

    try await wait { sleepFired.withLock { $0 != nil } }
    sleepFired.withLock {
      $0?.resume()
      $0 = nil
    }
    try await wait {
      if case .failed = harness.supervisor.runtimeStates[id] { return true }
      return false
    }

    #expect(proc.wasTerminated)
    if case .failed(let reason) = harness.supervisor.runtimeStates[id] {
      #expect(reason.contains("timed out"))
    } else {
      Issue.record("Expected failed state after handshake timeout")
    }
  }

  @Test("Crash clears activities, commands, and expanded card without auto-restarting")
  func crashClearsStateWithoutAutoRestart() throws {
    let harness = try makeHarness()
    try writeBundle(in: harness.folder)
    harness.supervisor.rescan()
    let plugin = try #require(harness.supervisor.discovered.first)
    let id = plugin.id

    #expect(harness.supervisor.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))
    let proc = try #require(harness.processHost.launched.first?.process)

    try proc.emitJSON(.ready(sdkVersion: "1.0.0"))
    #expect(proc.sentMessages == [.start])
    #expect(harness.supervisor.runtimeStates[id] == .running)
    #expect(harness.supervisor.hasRunningPlugin)

    try proc.emitJSON(
      .publishActivity(.init(id: "job", title: "Job", contentText: "50%", systemImage: "gear")))
    try proc.emitJSON(
      .registerCommands([.init(key: "cancel", title: "Cancel Job", systemImage: "xmark")]))
    try proc.emitJSON(.setExpandedText(title: "Job", body: "Running"))

    #expect(harness.hub.activities.ranked.count == 1)
    #expect(harness.hub.commands.search("cancel").count == 1)
    #expect(harness.supervisor.expandedCard(for: id)?.title == "Job")

    // Command dispatch forwards to child.
    let commandID = ContributionID(plugin: id, key: "cancel")
    #expect(harness.hub.commands.perform(commandID))
    #expect(proc.sentMessages.last == .performCommand(key: "cancel"))

    // Simulate crash.
    proc.emit(.exited(exitCode: 42))
    #expect(harness.hub.activities.ranked.isEmpty)
    #expect(harness.hub.commands.search("cancel").isEmpty)
    #expect(harness.supervisor.expandedCard(for: id) == nil)
    #expect(harness.processHost.launched.count == 1)  // never auto-restarts
    if case .crashed(let code, _) = harness.supervisor.runtimeStates[id] {
      #expect(code == 42)
    } else {
      Issue.record("Expected crashed state")
    }
  }

  @Test("stop() clears everything and ignores late callbacks from old session")
  func stopIgnoresLateCallbacks() throws {
    let harness = try makeHarness()
    try writeBundle(in: harness.folder)
    harness.supervisor.rescan()
    let plugin = try #require(harness.supervisor.discovered.first)
    let id = plugin.id

    #expect(harness.supervisor.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))
    let proc = try #require(harness.processHost.launched.first?.process)
    try proc.emitJSON(.ready(sdkVersion: "1.0.0"))
    try proc.emitJSON(
      .publishActivity(.init(id: "a", title: "A", contentText: "On", systemImage: "circle")))

    harness.supervisor.stop(plugin: id)
    #expect(proc.wasTerminated)
    #expect(harness.hub.activities.ranked.isEmpty)
    #expect(harness.supervisor.runtimeStates[id] == .stopped)
    #expect(!harness.supervisor.hasRunningPlugin)

    // Late message from stopped session must be completely ignored.
    try proc.emitJSON(
      .publishActivity(.init(id: "ghost", title: "Ghost", contentText: "X", systemImage: "circle")))
    #expect(harness.hub.activities.ranked.isEmpty)
    #expect(harness.supervisor.runtimeStates[id] == .stopped)
  }

  @Test("Focus Filter hides running external plugin and non-critical activities")
  func focusFilterHidesExternalPlugin() throws {
    let harness = try makeHarness()
    try writeBundle(in: harness.folder, id: "com.example.devtool", category: "developer")
    harness.supervisor.rescan()
    let plugin = try #require(harness.supervisor.discovered.first)
    let id = plugin.id

    #expect(harness.supervisor.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))
    let proc = try #require(harness.processHost.launched.first?.process)
    try proc.emitJSON(.ready(sdkVersion: "1.0.0"))
    // Even if a plugin requests `.critical`, supervisor clamps it to `.timeSensitive` so Focus
    // filters still suppress it.
    try proc.emitJSON(
      .publishActivity(
        .init(
          id: "status",
          title: "CI",
          contentText: "Green",
          systemImage: "checkmark",
          priority: .critical
        )))

    #expect(harness.supervisor.visibleRunningPlugins(under: .unrestricted).count == 1)
    #expect(harness.hub.activities.ranked.first?.activity.priority == .timeSensitive)

    let policy = FocusFilterPolicy(hiddenCategories: [.developer])
    harness.hub.focusPolicy = policy
    #expect(harness.supervisor.visibleRunningPlugins(under: policy).isEmpty)
    #expect(harness.hub.activities.ranked.isEmpty)
  }

  @Test("rescan() stops running plugin, invalidates trust on change, and prunes removed state")
  func rescanStopsModifiedPlugin() throws {
    let harness = try makeHarness()
    try writeBundle(in: harness.folder, body: "#!/bin/sh\necho v1\n")
    harness.supervisor.rescan()
    let initial = try #require(harness.supervisor.discovered.first)
    let id = initial.id

    #expect(harness.supervisor.trustAndEnable(id, expectedSHA256: initial.executableSHA256))
    let proc = try #require(harness.processHost.launched.first?.process)
    try proc.emitJSON(.ready(sdkVersion: "1.0.0"))
    #expect(harness.supervisor.runtimeStates[id] == .running)

    // Modify executable on disk.
    try harness.folder.write(
      "#!/bin/sh\necho v2\n", to: "plugins/Demo.notchplugin/run.sh", isExecutable: true)
    harness.supervisor.rescan()

    #expect(proc.wasTerminated)
    #expect(harness.supervisor.runtimeStates[id] == .stopped)
    let plugin = try #require(harness.supervisor.discovered.first)
    if case .trustInvalidated = harness.trustStore.status(
      for: id, executableSHA256: plugin.executableSHA256)
    {
      // expected
    } else {
      Issue.record("Expected trustInvalidated after binary modification")
    }

    // Removing the bundle prunes its stale runtime state entry.
    try FileManager.default.removeItem(
      at: harness.pluginsURL.appending(path: "Demo.notchplugin", directoryHint: .isDirectory))
    harness.supervisor.rescan()
    #expect(harness.supervisor.runtimeStates[id] == nil)
  }

  @Test("trustAndEnable rejects stale SHA-256 and reserved built-in IDs")
  func rejectsStaleApprovalAndReservedIDs() throws {
    let harness = try makeHarness(reservedIDs: [PluginID("com.notchrig.timers")])
    try writeBundle(in: harness.folder, folderName: "Demo.notchplugin", id: "com.example.demo")
    try writeBundle(in: harness.folder, folderName: "Spoof.notchplugin", id: "com.notchrig.timers")

    harness.supervisor.rescan()
    #expect(harness.supervisor.discovered.map(\.id) == [PluginID("com.example.demo")])
    #expect(
      harness.supervisor.discoveryErrors.contains {
        $0.kind == .reservedID(PluginID("com.notchrig.timers"))
      })

    let demoID = PluginID("com.example.demo")
    let staleHash = String(repeating: "0", count: 64)
    #expect(!harness.supervisor.trustAndEnable(demoID, expectedSHA256: staleHash))
    #expect(harness.supervisor.lastTrustError != nil)
    #expect(harness.processHost.launched.isEmpty)

    #expect(
      !harness.supervisor.trustAndEnable(PluginID("com.notchrig.timers"), expectedSHA256: staleHash)
    )
    #expect(harness.processHost.launched.isEmpty)
  }

  @Test("Declarative settings persist across stop/restart and re-sync on registerSettings")
  func settingsPersistAndResync() throws {
    let harness = try makeHarness()
    try writeBundle(in: harness.folder)
    harness.supervisor.rescan()
    let plugin = try #require(harness.supervisor.discovered.first)
    let id = plugin.id

    #expect(harness.supervisor.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))
    let firstProc = try #require(harness.processHost.launched.first?.process)
    try firstProc.emitJSON(.ready(sdkVersion: "1.2.0"))

    let schema: [ExternalPluginMessage.SettingFieldPayload] = [
      .init(key: "showBar", title: "Show Bar", kind: .toggle(defaultValue: true)),
      .init(key: "label", title: "Label", kind: .text(defaultValue: "Hi", placeholder: nil)),
      .init(key: "mode", title: "Mode", kind: .choice(options: ["A", "B"], defaultValue: "A")),
    ]
    try firstProc.emitJSON(.registerSettings(schema))

    #expect(harness.supervisor.settingsSchema(for: id) == schema)
    #expect(harness.supervisor.settingValue(forKey: "showBar", pluginID: id) == .bool(true))
    #expect(harness.supervisor.settingValue(forKey: "label", pluginID: id) == .string("Hi"))
    #expect(harness.supervisor.settingValue(forKey: "mode", pluginID: id) == .string("A"))
    #expect(
      firstProc.sentMessages.contains(.updateSetting(key: "showBar", value: .bool(true))))
    #expect(
      firstProc.sentMessages.contains(.updateSetting(key: "label", value: .string("Hi"))))
    #expect(
      firstProc.sentMessages.contains(.updateSetting(key: "mode", value: .string("A"))))

    // Updating values persists them and forwards to the plugin.
    harness.supervisor.setSettingValue(.bool(false), forKey: "showBar", pluginID: id)
    harness.supervisor.setSettingValue(.string("Custom"), forKey: "label", pluginID: id)
    harness.supervisor.setSettingValue(.string("B"), forKey: "mode", pluginID: id)

    // Unknown key, type mismatch, and invalid choice option are rejected.
    harness.supervisor.setSettingValue(.bool(true), forKey: "unknown", pluginID: id)
    harness.supervisor.setSettingValue(.number(42), forKey: "showBar", pluginID: id)
    harness.supervisor.setSettingValue(.string("Z"), forKey: "mode", pluginID: id)
    #expect(harness.supervisor.settingValue(forKey: "unknown", pluginID: id) == nil)
    #expect(harness.supervisor.settingValue(forKey: "showBar", pluginID: id) == .bool(false))
    #expect(harness.supervisor.settingValue(forKey: "mode", pluginID: id) == .string("B"))
    #expect(
      harness.store.value(
        ExternalPluginSettingValue.self, forKey: "external.\(id.rawValue).setting.label")
        == .string("Custom"))

    // Stopping clears in-memory schema & values, but preserves persisted values.
    harness.supervisor.stop(plugin: id)
    #expect(harness.supervisor.settingsSchema(for: id).isEmpty)
    #expect(harness.supervisor.settingValue(forKey: "label", pluginID: id) == nil)
    #expect(
      harness.store.value(
        ExternalPluginSettingValue.self, forKey: "external.\(id.rawValue).setting.label")
        == .string("Custom"))

    // Re-enabling and re-registering settings pushes persisted values back to the new process.
    #expect(harness.supervisor.setEnabled(true, for: id))
    let secondProc = try #require(harness.processHost.launched.last?.process)
    try secondProc.emitJSON(.ready(sdkVersion: "1.2.0"))
    try secondProc.emitJSON(.registerSettings(schema))

    #expect(harness.supervisor.settingValue(forKey: "showBar", pluginID: id) == .bool(false))
    #expect(harness.supervisor.settingValue(forKey: "label", pluginID: id) == .string("Custom"))
    #expect(harness.supervisor.settingValue(forKey: "mode", pluginID: id) == .string("B"))
    #expect(
      secondProc.sentMessages.contains(.updateSetting(key: "showBar", value: .bool(false))))
    #expect(
      secondProc.sentMessages.contains(.updateSetting(key: "label", value: .string("Custom"))))
    #expect(
      secondProc.sentMessages.contains(.updateSetting(key: "mode", value: .string("B"))))
  }

  @Test("setExpandedCard stores full payload and performCommand dispatches card actions")
  func expandedCardAndPerformCommand() throws {
    let harness = try makeHarness()
    try writeBundle(in: harness.folder)
    harness.supervisor.rescan()
    let plugin = try #require(harness.supervisor.discovered.first)
    let id = plugin.id

    // Stopped plugin refuses performCommand.
    #expect(!harness.supervisor.performCommand(key: "retry", for: id))

    #expect(harness.supervisor.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))
    let proc = try #require(harness.processHost.launched.first?.process)
    // Pre-handshake refuses performCommand.
    #expect(!harness.supervisor.performCommand(key: "retry", for: id))

    try proc.emitJSON(.ready(sdkVersion: "1.2.0"))
    try proc.emitJSON(
      .setExpandedCard(
        .init(
          title: "Deploy",
          subtitle: "prod",
          body: "Rolling out",
          rows: [.init(label: "Region", value: "eu-central-1", systemImage: "globe")],
          progress: .init(label: "Progress", value: 0.5, detail: "50%"),
          actions: [
            .init(
              title: "Retry", commandKey: "retry", systemImage: "arrow.clockwise", style: .prominent
            )
          ]
        )))

    let card = try #require(harness.supervisor.expandedCard(for: id))
    #expect(card.title == "Deploy")
    #expect(card.subtitle == "prod")
    #expect(card.body == "Rolling out")
    #expect(card.rows == [.init(label: "Region", value: "eu-central-1", systemImage: "globe")])
    #expect(card.progress == .init(label: "Progress", value: 0.5, detail: "50%"))
    #expect(
      card.actions == [
        .init(
          title: "Retry", commandKey: "retry", systemImage: "arrow.clockwise", style: .prominent)
      ])

    #expect(harness.supervisor.performCommand(key: "retry", for: id))
    #expect(proc.sentMessages.last == .performCommand(key: "retry"))

    // Backward-compatible `setExpandedText` replaces the card cleanly with empty extras.
    try proc.emitJSON(.setExpandedText(title: "Legacy", body: "Text only"))
    let legacy = try #require(harness.supervisor.expandedCard(for: id))
    #expect(legacy == ExternalPluginSupervisor.ExpandedCard(title: "Legacy", body: "Text only"))
  }
}
