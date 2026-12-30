import DevHubCore
import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginGitPRMonitor

/// A Keychain whose reads fail, as when the user denies the system prompt.
private actor DeniedKeychain: KeychainStore {
  private(set) var reads = 0

  func secret(for item: KeychainItem) throws -> String? {
    reads += 1
    throw KeychainError.system(status: -128)
  }

  func setSecret(_ secret: String, for item: KeychainItem) {}
  func removeSecret(for item: KeychainItem) {}
}

@MainActor
private struct FixesHarness {
  let store = InMemoryStore()
  let clock = TestClock()
  let hub: NotchRig
  let id = GitPRMonitorPlugin.manifest.id

  init(
    keychain: any KeychainStore, repositories: String = "",
    provider: @escaping @Sendable () -> any PullRequestProvider
  ) throws {
    hub = NotchRig(store: store)
    var configuration = PRMonitorConfiguration()
    configuration.isConnected = true
    configuration.repositories = repositories
    try store.setValue(configuration, forKey: "plugin.\(id).configuration")
    let clock = clock
    try hub.plugins.register(GitPRMonitorPlugin.self) {
      GitPRMonitorPlugin(
        keychain: keychain,
        makeProvider: { _, _ in provider() },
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
struct PRMonitorReviewFixesTests {
  @Test func deniedKeychainReadStopsPollingInsteadOfPromptingAgain() async throws {
    let keychain = DeniedKeychain()
    let test = try FixesHarness(keychain: keychain) { FakeProvider(makeSnapshot()) }
    let model = try test.model()
    try await waitUntil { !model.isPolling }

    #expect(model.state == .failed(PRMonitorError.keychain.description))
    #expect(!model.state.description.contains("-128"))
    await test.clock.advance(by: 10_000)
    #expect(await keychain.reads == 1)
    #expect(test.clock.sleeperCount == 0)
  }

  @Test func mistypedRepositoriesDoNotWatchEverything() async throws {
    let calls = Mutex(0)
    let keychain = InMemoryKeychain([PRMonitorModel.keychainItem: "ghp_TEST_TOKEN"])
    let test = try FixesHarness(
      keychain: keychain, repositories: "https://github.com/foo/bar"
    ) {
      calls.withLock { $0 += 1 }
      return FakeProvider(makeSnapshot())
    }
    let model = try test.model()
    try await waitUntil { !model.isPolling }
    #expect(model.state == .failed(PRMonitorError.invalidRepositories.description))
    #expect(calls.withLock { $0 } == 0)
    #expect(await keychain.accessCount == 0)

    // Fixing the entry resumes polling after the edit debounce.
    model.configuration.repositories = "foo/bar"
    await test.clock.advance(by: PRMonitorModel.editDebounce)
    try await waitUntil { calls.withLock { $0 } == 1 }
    #expect(model.snapshot != nil)
  }

  @Test func failingPullRequestDetailsDoNotAbortThePoll() async throws {
    let http = StubPRHTTPClient { request in
      let path = request.url?.path ?? ""
      let query = request.url?.query ?? ""
      switch path {
      case "/search/issues" where query.contains("author"):
        return .init(
          body: GitHubFixtures.search([
            GitHubFixtures.searchItem(1), GitHubFixtures.searchItem(2),
          ]))
      case "/search/issues": return .init(body: GitHubFixtures.search([]))
      case "/repos/octo/hello/pulls/1": return .init(status: 404, body: "{}")
      case "/repos/octo/hello/pulls/2": return .init(body: GitHubFixtures.pull(sha: "beef"))
      case let path where path.hasSuffix("/check-runs"):
        return .init(body: GitHubFixtures.checkRuns([("completed", "failure")]))
      default: return .init(body: GitHubFixtures.combinedStatus([]))
      }
    }
    let provider = GitHubProvider(token: "ghp_SECRET", http: http, options: PRFetchOptions())
    let snapshot = try await provider.fetchSnapshot(now: fixtureDate)

    #expect(snapshot.authored.map(\.ref.number) == [1, 2])
    #expect(snapshot.authored.map(\.ci) == [.none, .failing])
    // Only the readable pull request costs check requests.
    let paths = await http.requestedPaths
    #expect(
      paths.filter { $0.hasSuffix("/check-runs") } == ["/repos/octo/hello/commits/beef/check-runs"])
  }

  @Test(arguments: [PRMonitorError.keychain, .invalidRepositories])
  func problemsOnlyTheUserCanFixStopPolling(error: PRMonitorError) {
    #expect(
      PollSchedule.delay(
        after: .failure(error, consecutiveFailures: 1), interval: 120, now: fixtureDate) == nil)
  }
}

extension PRMonitorModel.LoadState {
  fileprivate var description: String {
    if case .failed(let message) = self { message } else { "" }
  }
}
