import Foundation
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import NotchPluginSDK

@MainActor
struct PluginContextTests {
  private let hub = NotchHub(store: InMemoryStore())
  private let probe = Probe()
  private let context: PluginContext

  init() throws {
    try hub.plugins.register(ProbePlugin.self) { [probe] in ProbePlugin(probe: probe) }
    context = try #require(probe.context)
  }

  @Test func promptsForDeclaredPermission() async throws {
    #expect(try await context.requestAccess(to: .camera) { true })
    #expect(try await !context.requestAccess(to: .camera) { false })
  }

  @Test func neverPromptsForUndeclaredPermission() async {
    var didPrompt = false
    await #expect(throws: PluginContextError.undeclaredPermission(.microphone)) {
      try await context.requestAccess(to: .microphone) {
        didPrompt = true
        return true
      }
    }
    #expect(!didPrompt)
  }

  @Test func neverPromptsWhileDisabled() async {
    hub.plugins.setEnabled(false, for: ProbePlugin.manifest.id)

    var didPrompt = false
    await #expect(throws: PluginContextError.inactive) {
      try await context.requestAccess(to: .camera) {
        didPrompt = true
        return true
      }
    }
    #expect(!didPrompt)
  }

  @Test func discardsGrantWhenDisabledDuringPrompt() async {
    await #expect(throws: PluginContextError.inactive) {
      try await context.requestAccess(to: .camera) {
        hub.plugins.setEnabled(false, for: ProbePlugin.manifest.id)
        return true
      }
    }
  }

  @Test func forgetsFinishedTasks() async {
    let before = context.runningTaskCount
    let task = context.run {}
    #expect(context.runningTaskCount == before + 1)

    await task.value
    #expect(context.runningTaskCount == before)
  }

  @Test func isolatesPreferencesBetweenPlugins() throws {
    let store = InMemoryStore()
    let host = SilentHost()
    let first = PluginContext(manifest: ProbePlugin.manifest, host: host, store: store)
    let second = PluginContext(manifest: OptInPlugin.manifest, host: host, store: store)

    try first.setPreference(7, forKey: "count")

    #expect(first.preference(Int.self, forKey: "count") == 7)
    #expect(second.preference(Int.self, forKey: "count") == nil)
  }

  @Test func roundTripsAllPermissionsThroughJSON() throws {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    for permission in PluginPermission.allCases {
      let data = try encoder.encode(permission)
      let decoded = try decoder.decode(PluginPermission.self, from: data)
      #expect(decoded == permission)
    }
  }

  @Test func allowsNewPermissionsWhenDeclaredAndRejectsUndeclared() async throws {
    let declared: Set<PluginPermission> = [
      .bluetooth,
      .downloadsFolder,
      .localNetwork,
      .location,
      .screenRecording,
    ]
    let manifest = PluginManifest(
      id: PluginID("dev.notchhub.tests.new-permissions"),
      name: "New Permissions",
      summary: "Verifies newly added permission cases.",
      category: .system,
      systemImage: "lock.shield",
      permissions: declared
    )
    let ctx = PluginContext(manifest: manifest, host: SilentHost(), store: InMemoryStore())

    for permission in declared {
      #expect(try await ctx.requestAccess(to: permission) { true })
    }

    var didPrompt = false
    await #expect(throws: PluginContextError.undeclaredPermission(.camera)) {
      try await ctx.requestAccess(to: .camera) {
        didPrompt = true
        return true
      }
    }
    #expect(!didPrompt)
  }
}

@MainActor
private final class SilentHost: PluginHost {
  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
}
