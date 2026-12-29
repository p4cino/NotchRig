import DevHubCore
import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginGitPRMonitor

/// Counts and records the provider factory calls.
private final class PRPluginRecorder: Sendable {
  struct Creation: Sendable {
    let token: String
    let options: PRFetchOptions
  }

  private let storage = Mutex<[Creation]>([])

  var creations: [Creation] {
    storage.withLock { $0 }
  }

  func record(token: String, options: PRFetchOptions) {
    storage.withLock { $0.append(Creation(token: token, options: options)) }
  }
}

/// A factory that records its calls and returns `provider`.
private func prPluginFactory(
  _ recorder: PRPluginRecorder, _ provider: any PullRequestProvider
) -> PRMonitorModel.ProviderFactory {
  { token, options in
    recorder.record(token: token, options: options)
    return provider
  }
}

/// A hub with the monitor plugin registered on a fake clock. An enabled plugin polls at once.
@MainActor
private final class PRPluginFixture {
  static let configurationKey = "plugin.dev.notchhub.gitprmonitor.configuration"

  let store: InMemoryStore
  let hub: NotchHub
  let keychain: InMemoryKeychain
  let clock: TestClock
  let pluginID = GitPRMonitorPlugin.manifest.id

  init(
    store: InMemoryStore = InMemoryStore(),
    configuration: PRMonitorConfiguration? = nil,
    secrets: [KeychainItem: String] = [PRMonitorModel.keychainItem: "ghp_TEST_TOKEN"],
    enabled: Bool = true,
    makeProvider: @escaping PRMonitorModel.ProviderFactory
  ) throws {
    // Seeded before registration, so the first start already sees a connected plugin.
    if let configuration {
      try store.setValue(configuration, forKey: Self.configurationKey)
    }
    let testClock = TestClock()
    let keychain = InMemoryKeychain(secrets)
    let hub = NotchHub(store: store)
    let pollClock = PollClock(now: { testClock.now }, sleep: { try await testClock.sleep($0) })
    try hub.plugins.register(GitPRMonitorPlugin.self) {
      GitPRMonitorPlugin(
        keychain: keychain, makeProvider: makeProvider, clock: pollClock,
        opener: { _ in })
    }
    if enabled {
      hub.plugins.setEnabled(true, for: GitPRMonitorPlugin.manifest.id)
    }
    self.store = store
    self.hub = hub
    self.keychain = keychain
    self.clock = testClock
  }

  var model: PRMonitorModel? {
    (hub.plugins.activePlugin(pluginID) as? GitPRMonitorPlugin)?.model
  }

  /// The plugin's activity with `key`, as the notch ranks it.
  func activity(_ key: String) -> LiveActivity? {
    hub.activities.ranked.first { $0.id == ContributionID(plugin: pluginID, key: key) }?.activity
  }
}

private func prPluginConnected() -> PRMonitorConfiguration {
  var configuration = PRMonitorConfiguration()
  configuration.isConnected = true
  return configuration
}

/// Holds a model weakly, so a test can check that the host released it.
private final class PRPluginWeakModel {
  weak var model: PRMonitorModel?

  init(_ model: PRMonitorModel?) {
    self.model = model
  }
}

@MainActor
struct GitPRMonitorPluginTests {
  @Test func manifestIsAnOptInDeveloperPluginThatNeedsOnlyTheKeychain() {
    let manifest = GitPRMonitorPlugin.manifest
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .devHub)
    #expect(manifest.permissions == [.keychain])
    #expect(manifest.id.rawValue == "dev.notchhub.gitprmonitor")
    #expect(manifest.category == .developer)
    #expect(manifest.shortName.count <= 8)
    #expect(!manifest.shortName.contains(" "))
  }

  @Test func neverConnectedPluginIsInertButRegistersItsCommands() async throws {
    let recorder = PRPluginRecorder()
    let provider = FakeProvider(makeSnapshot())
    let fixture = try PRPluginFixture(makeProvider: prPluginFactory(recorder, provider))
    await settle()

    #expect(await fixture.keychain.accessCount == 0)
    #expect(recorder.creations.isEmpty)
    #expect(provider.callCount == 0)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.hub.activities.ranked.isEmpty)
    let model = try #require(fixture.model)
    #expect(!model.isPolling)
    #expect(model.state == .idle)

    let keys = fixture.hub.commands.search("").filter { $0.id.plugin == fixture.pluginID }
      .map(\.command.key)
    #expect(keys.count == 3)
    #expect(
      Set(keys) == [
        "refresh", PRActivityPlanner.openFailingCommandKey, PRActivityPlanner.openReviewCommandKey,
      ])
  }

  @Test func connectedPluginPollsAtOnceThenOnTheInterval() async throws {
    let recorder = PRPluginRecorder()
    let provider = FakeProvider(makeSnapshot(authored: [makePullRequest(1, ci: .failing)]))
    let fixture = try PRPluginFixture(
      configuration: prPluginConnected(), makeProvider: prPluginFactory(recorder, provider))
    let model = try #require(fixture.model)

    try await waitUntil { model.state == .loaded(at: fixture.clock.now) }
    #expect(recorder.creations.count == 1)
    #expect(recorder.creations.first?.token == "ghp_TEST_TOKEN")
    #expect(recorder.creations.first?.options == PRMonitorConfiguration().fetchOptions)
    #expect(await fixture.keychain.accessCount == 1)
    #expect(model.snapshot != nil)
    let ci = try #require(fixture.hub.activities.ranked.first { $0.id.key == "ci" })
    #expect(ci.activity.priority == .timeSensitive)
    try await waitUntil { fixture.clock.sleeperCount == 1 }

    await fixture.clock.advance(by: 119)
    await settle()
    #expect(provider.callCount == 1)
    await fixture.clock.advance(by: 1)
    try await waitUntil { provider.callCount == 2 }
    // The token is cached, so the Keychain is read once.
    #expect(await fixture.keychain.accessCount == 1)
  }

  @Test func disablingWhileSleepingCancelsEverythingAndStopsAllTraffic() async throws {
    let recorder = PRPluginRecorder()
    let provider = FakeProvider(makeSnapshot(authored: [makePullRequest(1, ci: .failing)]))
    let fixture = try PRPluginFixture(
      configuration: prPluginConnected(), makeProvider: prPluginFactory(recorder, provider))
    try await waitUntil { fixture.clock.sleeperCount == 1 }
    let weakModel = PRPluginWeakModel(fixture.model)
    #expect(weakModel.model != nil)

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await settle()
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.activity("ci") == nil)
    #expect(fixture.hub.commands.search("").allSatisfy { $0.id.plugin != fixture.pluginID })
    #expect(fixture.hub.plugins.activePlugin(fixture.pluginID) == nil)
    #expect(weakModel.model == nil)

    let keychainAccesses = await fixture.keychain.accessCount
    await fixture.clock.advance(by: 10_000)
    await settle()
    #expect(provider.callCount == 1)
    #expect(recorder.creations.count == 1)
    #expect(await fixture.keychain.accessCount == keychainAccesses)
  }

  @Test func disablingDuringAPollDiscardsItsResult() async throws {
    let gated = GatedProvider(snapshot: makeSnapshot(authored: [makePullRequest(1, ci: .failing)]))
    let fixture = try PRPluginFixture(
      configuration: prPluginConnected(),
      makeProvider: prPluginFactory(PRPluginRecorder(), gated))
    try await waitUntil { gated.startedCount == 1 }
    let weakModel = PRPluginWeakModel(fixture.model)

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    gated.release()
    await settle()
    #expect(weakModel.model == nil)
    #expect(fixture.activity("ci") == nil)
    #expect(fixture.hub.activities.ranked.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(gated.startedCount == 1)
  }

  @Test func staleModelCannotTouchTheKeychainAfterDisabling() async throws {
    let fixture = try PRPluginFixture(
      configuration: prPluginConnected(),
      makeProvider: prPluginFactory(PRPluginRecorder(), FakeProvider(makeSnapshot())))
    fixture.hub.plugins.setEnabled(true, for: fixture.pluginID)
    let stale = try #require(fixture.model)
    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)

    let secrets = await fixture.keychain.secrets
    let accesses = await fixture.keychain.accessCount
    stale.saveToken("ghp_STALE")
    stale.removeToken()
    await settle()
    #expect(await fixture.keychain.secrets == secrets)
    #expect(await fixture.keychain.accessCount == accesses)
  }

  @Test func reenablingStartsAFreshInstanceThatPollsAgain() async throws {
    let recorder = PRPluginRecorder()
    let provider = FakeProvider(makeSnapshot(authored: [makePullRequest(1, ci: .failing)]))
    let fixture = try PRPluginFixture(
      configuration: prPluginConnected(), makeProvider: prPluginFactory(recorder, provider))
    try await waitUntil { fixture.clock.sleeperCount == 1 }
    let oldModel = PRPluginWeakModel(fixture.model)

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await settle()
    #expect(oldModel.model == nil)

    fixture.hub.plugins.setEnabled(true, for: fixture.pluginID)
    try await waitUntil { fixture.activity("ci") != nil }
    await settle()
    #expect(fixture.model != nil)
    #expect(recorder.creations.count == 2)
    #expect(provider.callCount == 2)
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test func disablingStopsSynchronously() async throws {
    let fixture = try PRPluginFixture(
      configuration: prPluginConnected(),
      makeProvider: prPluginFactory(PRPluginRecorder(), FakeProvider(makeSnapshot())))
    let model = try #require(fixture.model)
    #expect(model.isPolling)

    // No settle: the host must have stopped the plugin before `setEnabled` returns.
    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    #expect(fixture.hub.plugins.activePlugin(fixture.pluginID) == nil)
    #expect(!model.isPolling)
  }

  @Test func pluginDisabledByTheUserStaysOffAcrossRestarts() async throws {
    let first = try PRPluginFixture(
      configuration: prPluginConnected(),
      makeProvider: prPluginFactory(PRPluginRecorder(), FakeProvider(makeSnapshot())))
    first.hub.plugins.setEnabled(false, for: first.pluginID)

    let recorder = PRPluginRecorder()
    let second = try PRPluginFixture(
      store: first.store, enabled: false,
      makeProvider: prPluginFactory(recorder, FakeProvider(makeSnapshot())))
    await settle()
    #expect(second.model == nil)
    #expect(!second.hub.plugins.isEnabled(second.pluginID))
    #expect(await second.keychain.accessCount == 0)
    #expect(recorder.creations.isEmpty)
    #expect(second.clock.sleeperCount == 0)
  }

  @Test func paletteRefreshPollsNow() async throws {
    let provider = FakeProvider(makeSnapshot())
    let fixture = try PRPluginFixture(
      configuration: prPluginConnected(),
      makeProvider: prPluginFactory(PRPluginRecorder(), provider))
    try await waitUntil { provider.callCount == 1 }
    try await waitUntil { fixture.clock.sleeperCount == 1 }

    let refresh = ContributionID(plugin: fixture.pluginID, key: "refresh")
    #expect(fixture.hub.commands.perform(refresh))
    try await waitUntil { provider.callCount == 2 }
  }

  /// The whole path with the real GitHub provider over a stubbed HTTP client.
  @Test func oneGitHubPollReachesTheNotchWithoutLeakingTheToken() async throws {
    let http = StubPRHTTPClient { request in
      let url = request.url?.absoluteString ?? ""
      let path = request.url?.path ?? ""
      if path == "/search/issues" {
        let item =
          url.contains("review-requested")
          ? GitHubFixtures.searchItem(7, repository: "octo/review", title: "Review me")
          : GitHubFixtures.searchItem(1)
        return .init(body: GitHubFixtures.search([item]))
      }
      if path.hasSuffix("/pulls/1") {
        return .init(body: GitHubFixtures.pull(sha: "0123abcd"))
      }
      if path.hasSuffix("/check-runs") {
        return .init(body: GitHubFixtures.checkRuns([("completed", "failure")]))
      }
      if path.hasSuffix("/status") {
        return .init(body: GitHubFixtures.combinedStatus([]))
      }
      return .init(status: 404, body: "{}")
    }
    let fixture = try PRPluginFixture(configuration: prPluginConnected()) { token, options in
      GitHubProvider(token: token, http: http, options: options)
    }
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }
    await settle()

    let snapshot = try #require(model.snapshot)
    #expect(snapshot.authored.map(\.ref.id) == ["octo/hello#1"])
    #expect(snapshot.authored.first?.ci == .failing)
    #expect(snapshot.reviewRequests.map(\.ref.id) == ["octo/review#7"])
    #expect(fixture.activity("ci")?.content == .text("1 failing"))
    #expect(fixture.activity("reviews")?.content == .text("1 review"))
    // One poll is five requests: the authored search, its pull, two CI reads and the review search.
    #expect(await http.requests.count == 5)

    // A second poll repeats the same five requests. Then the plugin is disabled.
    await fixture.clock.advance(by: 120)
    try await waitUntil { await http.requests.count == 10 }
    let requests = await http.requests
    #expect(
      requests.allSatisfy {
        $0.value(forHTTPHeaderField: "Authorization") == "Bearer ghp_TEST_TOKEN"
      })

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await settle()
    await fixture.clock.advance(by: 10_000)
    await settle()
    #expect(await http.requests.count == 10)

    for data in fixture.store.storage.values {
      #expect(!String(decoding: data, as: UTF8.self).contains("ghp_TEST_TOKEN"))
    }
  }
}
