import DevHubCore
import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginGitPRMonitor

@MainActor
private struct PollingHarness {
  private let store = InMemoryStore()
  let clock = TestClock()
  private let hub: NotchHub
  private let id = GitPRMonitorPlugin.manifest.id

  init(provider: any PullRequestProvider) throws {
    hub = NotchHub(store: store)
    var configuration = PRMonitorConfiguration()
    configuration.isConnected = true
    try store.setValue(configuration, forKey: "plugin.\(id).configuration")
    let keychain = InMemoryKeychain([PRMonitorModel.keychainItem: "ghp_TEST_TOKEN"])
    let clock = clock
    try hub.plugins.register(GitPRMonitorPlugin.self) {
      GitPRMonitorPlugin(
        keychain: keychain,
        makeProvider: { _, _ in provider },
        clock: PollClock(now: { clock.now }, sleep: { try await clock.sleep($0) }),
        opener: { _ in })
    }
    hub.plugins.setEnabled(true, for: GitPRMonitorPlugin.manifest.id)
  }

  func model() throws -> PRMonitorModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? GitPRMonitorPlugin)
    return try #require(plugin.model)
  }
}

@MainActor
struct PRMonitorPollingStateTests {
  @Test func rejectedTokenEndsPollingAndSaysSo() async throws {
    let provider = FakeProvider([.failure(.unauthorized)])
    let test = try PollingHarness(provider: provider)
    let model = try test.model()
    try await waitUntil { !model.isPolling }

    #expect(model.state == .failed(PRMonitorError.unauthorized.description))
    #expect(test.clock.sleeperCount == 0)
    await test.clock.advance(by: 10_000)
    #expect(provider.callCount == 1)
  }

  @Test func replacingTheLoopKeepsPollingFlagSet() async throws {
    let provider = FakeProvider(makeSnapshot())
    let test = try PollingHarness(provider: provider)
    let model = try test.model()
    try await waitUntil { test.clock.sleeperCount == 1 }

    // The old loop ends while the new one starts; the old one must not clear the new one's task.
    model.refresh()
    try await waitUntil { provider.callCount == 2 }
    await settle()

    #expect(model.isPolling)
    #expect(test.clock.sleeperCount == 1)
    await test.clock.advance(by: TimeInterval(PRMonitorConfiguration.defaultInterval))
    #expect(provider.callCount == 3)
  }
}
