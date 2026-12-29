import DevHubCore
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginGitPRMonitor

/// A Keychain whose writes fail, as when the user denies access in the system prompt.
private actor FailingWriteKeychain: KeychainStore {
  private(set) var secret: String?

  init(secret: String?) {
    self.secret = secret
  }

  func secret(for item: KeychainItem) -> String? { secret }

  func setSecret(_ secret: String, for item: KeychainItem) throws {
    throw KeychainError.system(status: -128)
  }

  func removeSecret(for item: KeychainItem) throws {
    throw KeychainError.system(status: -128)
  }
}

private final class ProviderCallCounter: Sendable {
  private let storage = Mutex(0)

  var value: Int { storage.withLock { $0 } }

  func increment() {
    storage.withLock { $0 += 1 }
  }
}

@MainActor
struct PRMonitorKeychainFailureTests {
  private let store = InMemoryStore()
  private let clock = TestClock()
  private let calls = ProviderCallCounter()
  private let hub: NotchHub
  private let id = GitPRMonitorPlugin.manifest.id

  init() throws {
    hub = NotchHub(store: store)
    var configuration = PRMonitorConfiguration()
    configuration.isConnected = true
    try store.setValue(configuration, forKey: "plugin.\(id).configuration")
    let keychain = FailingWriteKeychain(secret: "ghp_OLD_TOKEN")
    let calls = calls
    let clock = clock
    try hub.plugins.register(GitPRMonitorPlugin.self) {
      GitPRMonitorPlugin(
        keychain: keychain,
        makeProvider: { _, _ in
          calls.increment()
          return FakeProvider(makeSnapshot())
        },
        clock: PollClock(now: { clock.now }, sleep: { try await clock.sleep($0) }),
        opener: { _ in })
    }
    hub.plugins.setEnabled(true, for: GitPRMonitorPlugin.manifest.id)
  }

  private func model() throws -> PRMonitorModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? GitPRMonitorPlugin)
    return try #require(plugin.model)
  }

  @Test(arguments: ["save", "remove"])
  func failedKeychainChangeKeepsWatchingWithTheOldToken(action: String) async throws {
    let model = try model()
    try await waitUntil { model.state != .loading && model.snapshot != nil }
    #expect(calls.value == 1)

    if action == "save" {
      model.saveToken("ghp_NEW_TOKEN")
    } else {
      model.removeToken()
    }
    try await waitUntil { model.notice != nil }

    // The item was not changed, so the monitor stays connected and polls again.
    #expect(model.notice == KeychainError.system(status: -128).description)
    #expect(model.configuration.isConnected)
    try await waitUntil { calls.value == 2 }
    #expect(model.isPolling)
    #expect(!(model.notice ?? "").contains("ghp_"))
  }
}
