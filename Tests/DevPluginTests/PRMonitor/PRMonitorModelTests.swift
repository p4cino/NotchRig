import DevHubCore
import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginGitPRMonitor

/// Records each provider the factory creates and hands out the provider the test set.
private final class PRModelProbe: Sendable {
  struct Creation: Equatable, Sendable {
    let token: String
    let options: PRFetchOptions
  }

  private struct State {
    var creations: [Creation] = []
    var provider: any PullRequestProvider
  }

  private let state: Mutex<State>

  init(provider: any PullRequestProvider) {
    state = Mutex(State(provider: provider))
  }

  var creations: [Creation] {
    state.withLock { $0.creations }
  }

  var factory: PRMonitorModel.ProviderFactory {
    { [self] token, options in
      state.withLock { box in
        box.creations.append(Creation(token: token, options: options))
        return box.provider
      }
    }
  }
}

/// Records the URLs the model hands to the opener.
private final class PRModelOpenLog: Sendable {
  private let storage = Mutex<[URL]>([])

  var urls: [URL] {
    storage.withLock { $0 }
  }

  func record(_ url: URL) {
    storage.withLock { $0.append(url) }
  }
}

/// A hub with the monitor plugin registered on a fake clock. An enabled plugin polls at once.
@MainActor
private final class PRModelFixture {
  static let configurationKey = "plugin.dev.notchhub.gitprmonitor.configuration"
  static let seenKey = "plugin.dev.notchhub.gitprmonitor.seen-reviews"

  let store: InMemoryStore
  let hub: NotchHub
  let keychain: InMemoryKeychain
  let clock: TestClock
  let probe: PRModelProbe
  let opened: PRModelOpenLog
  let pluginID = GitPRMonitorPlugin.manifest.id

  init(
    store: InMemoryStore = InMemoryStore(),
    configuration: PRMonitorConfiguration? = nil,
    secrets: [KeychainItem: String] = [PRMonitorModel.keychainItem: "ghp_TEST_TOKEN"],
    provider: any PullRequestProvider = FakeProvider(makeSnapshot())
  ) throws {
    // Seeded before registration, so the first start already sees a connected plugin.
    if let configuration {
      try store.setValue(configuration, forKey: Self.configurationKey)
    }
    let testClock = TestClock()
    let probe = PRModelProbe(provider: provider)
    let keychain = InMemoryKeychain(secrets)
    let opened = PRModelOpenLog()
    let hub = NotchHub(store: store)
    let pollClock = PollClock(now: { testClock.now }, sleep: { try await testClock.sleep($0) })
    try hub.plugins.register(GitPRMonitorPlugin.self) {
      GitPRMonitorPlugin(
        keychain: keychain, makeProvider: probe.factory, clock: pollClock,
        opener: { opened.record($0) })
    }
    hub.plugins.setEnabled(true, for: GitPRMonitorPlugin.manifest.id)
    self.store = store
    self.hub = hub
    self.keychain = keychain
    self.clock = testClock
    self.probe = probe
    self.opened = opened
  }

  var model: PRMonitorModel? {
    (hub.plugins.activePlugin(pluginID) as? GitPRMonitorPlugin)?.model
  }

  /// The plugin's activity with `key`, as the notch ranks it.
  func activity(_ key: String) -> LiveActivity? {
    hub.activities.ranked.first { $0.id == ContributionID(plugin: pluginID, key: key) }?.activity
  }
}

private func prModelConnected() -> PRMonitorConfiguration {
  var configuration = PRMonitorConfiguration()
  configuration.isConnected = true
  return configuration
}

/// One failing pull request of the user and one review request.
private func prModelSample() -> PullRequestSnapshot {
  makeSnapshot(
    authored: [makePullRequest(1, ci: .failing)],
    reviewRequests: [makePullRequest(2, role: .reviewRequested)])
}

private func prModelReviews(_ numbers: [Int]) -> PullRequestSnapshot {
  makeSnapshot(reviewRequests: numbers.map { makePullRequest($0, role: .reviewRequested) })
}

private func prModelIsLoaded(_ state: PRMonitorModel.LoadState) -> Bool {
  if case .loaded = state { return true }
  return false
}

@MainActor
struct PRMonitorModelTests {
  // MARK: Saving and removing the token

  @Test func savingTokenStoresItOnlyInTheKeychain() async throws {
    let fixture = try PRModelFixture(secrets: [:])
    let model = try #require(fixture.model)
    model.saveToken("  ghp_NEW_TOKEN \n")
    try await waitUntil { fixture.probe.creations.count == 1 }
    await settle()

    #expect(await fixture.keychain.secrets[PRMonitorModel.keychainItem] == "ghp_NEW_TOKEN")
    #expect(model.configuration.isConnected)
    #expect(model.notice == "The token is saved in the Keychain.")
    #expect(model.notice?.contains("ghp_NEW_TOKEN") != true)
    #expect(fixture.probe.creations.map(\.token) == ["ghp_NEW_TOKEN"])
    let saved = fixture.store.value(
      PRMonitorConfiguration.self, forKey: PRModelFixture.configurationKey)
    #expect(saved?.isConnected == true)
    for data in fixture.store.storage.values {
      #expect(!String(decoding: data, as: UTF8.self).contains("ghp_NEW_TOKEN"))
    }
  }

  @Test func savingAnotherTokenWhileConnectedRestartsPollingWithIt() async throws {
    let fixture = try PRModelFixture(configuration: prModelConnected())
    try await waitUntil { fixture.clock.sleeperCount == 1 }
    let model = try #require(fixture.model)

    model.saveToken("ghp_SECOND")
    try await waitUntil { fixture.probe.creations.count == 2 }
    await settle()
    #expect(fixture.probe.creations.map(\.token) == ["ghp_TEST_TOKEN", "ghp_SECOND"])
    // The old poll is gone: exactly one task waits for the next interval.
    #expect(fixture.clock.sleeperCount == 1)
    #expect(await fixture.keychain.secrets[PRMonitorModel.keychainItem] == "ghp_SECOND")
  }

  @Test(arguments: ["", " \n\t "])
  func blankTokenDoesNothing(_ text: String) async throws {
    let fixture = try PRModelFixture(secrets: [:])
    let model = try #require(fixture.model)
    model.saveToken(text)
    await settle()

    #expect(model.notice == nil)
    #expect(await fixture.keychain.accessCount == 0)
    #expect(await fixture.keychain.secrets.isEmpty)
    #expect(!model.configuration.isConnected)
  }

  @Test(arguments: [
    "ghp abc",
    "ghp\nabc",
    "ghp\tabc",
    "ghp_\u{00E9}",
    "ghp\u{0007}",
    "ghp\u{7F}",
    "Authorization: Bearer ghp_x",
  ])
  func rejectsTextThatIsNotAHeaderSafeToken(_ text: String) async throws {
    let fixture = try PRModelFixture(secrets: [:])
    let model = try #require(fixture.model)
    model.saveToken(text)
    await settle()

    #expect(model.notice == "That does not look like a GitHub token.")
    #expect(await fixture.keychain.accessCount == 0)
    #expect(await fixture.keychain.secrets.isEmpty)
    #expect(!model.configuration.isConnected)
  }

  @Test func removingTokenStopsPollingAndForgetsWhatWasShown() async throws {
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(prModelSample()))
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }
    #expect(fixture.activity("ci") != nil)
    #expect(fixture.activity("reviews") != nil)

    model.removeToken()
    try await waitUntil { model.notice == "The token is removed." }
    await settle()
    #expect(await fixture.keychain.secrets.isEmpty)
    #expect(!model.configuration.isConnected)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(model.snapshot == nil)
    #expect(model.unreadReviewIDs.isEmpty)
    #expect(fixture.activity("ci") == nil)
    #expect(fixture.activity("reviews") == nil)
    #expect(model.state == .idle)

    model.refresh()
    await settle()
    #expect(model.notice == PRMonitorError.missingToken.description)
    #expect(fixture.probe.creations.count == 1)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func rapidSaveThenRemoveLeavesNoTokenAndNoPolling() async throws {
    let fixture = try PRModelFixture(secrets: [:])
    let model = try #require(fixture.model)
    model.saveToken("ghp_RAPID")
    model.removeToken()
    try await waitUntil { model.notice == "The token is removed." }
    await settle()

    #expect(await fixture.keychain.secrets.isEmpty)
    #expect(!model.configuration.isConnected)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.probe.creations.isEmpty)
  }

  // MARK: Failures

  @Test func unauthorizedStopsPollingAndClearsWhatWasShown() async throws {
    let provider = FakeProvider([.success(prModelSample()), .failure(.unauthorized)])
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    let model = try #require(fixture.model)
    try await waitUntil { fixture.clock.sleeperCount == 1 }

    await fixture.clock.advance(by: 120)
    try await waitUntil { model.state == .failed(PRMonitorError.unauthorized.description) }
    await settle()
    #expect(model.snapshot == nil)
    #expect(fixture.activity("ci") == nil)
    #expect(fixture.activity("reviews") == nil)
    #expect(fixture.clock.sleeperCount == 0)

    await fixture.clock.advance(by: 10_000)
    await settle()
    #expect(provider.callCount == 2)
  }

  @Test func missingTokenStopsBeforeAnyProviderExists() async throws {
    let fixture = try PRModelFixture(configuration: prModelConnected(), secrets: [:])
    let model = try #require(fixture.model)
    try await waitUntil { model.state == .failed(PRMonitorError.missingToken.description) }

    await fixture.clock.advance(by: 10_000)
    await settle()
    #expect(model.snapshot == nil)
    #expect(fixture.probe.creations.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(await fixture.keychain.accessCount == 1)
  }

  @Test func rateLimitWaitsUntilTheReset() async throws {
    // GitHub says the window reopens at t = 600 s, so the next poll is at 601 s.
    let provider = FakeProvider([
      .failure(.rateLimited(until: Date(timeIntervalSinceReferenceDate: 600))),
      .success(prModelSample()),
    ])
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    let model = try #require(fixture.model)
    try await waitUntil {
      model.state == .failed(PRMonitorError.rateLimited(until: nil).description)
    }

    await fixture.clock.advance(by: 120)
    await settle()
    #expect(provider.callCount == 1)
    await fixture.clock.advance(by: 480)
    await settle()
    #expect(provider.callCount == 1)
    await fixture.clock.advance(by: 1)
    try await waitUntil { provider.callCount == 2 }
  }

  @Test func nearlyExhaustedQuotaWaitsForTheReset() async throws {
    let limit = RateLimit(remaining: 2, resetAt: Date(timeIntervalSinceReferenceDate: 900))
    let provider = FakeProvider(makeSnapshot(rateLimit: limit))
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    try await waitUntil { fixture.clock.sleeperCount == 1 }

    await fixture.clock.advance(by: 900)
    await settle()
    #expect(provider.callCount == 1)
    await fixture.clock.advance(by: 1)
    try await waitUntil { provider.callCount == 2 }
  }

  @Test func networkFailuresBackOffAndCap() async throws {
    let provider = FakeProvider([.failure(.network)])
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    try await waitUntil { provider.callCount == 1 }
    try await waitUntil { fixture.clock.sleeperCount == 1 }

    // Retries wait one interval, then 2x, then 4x, and never more than 15 minutes.
    let steps: [(wait: TimeInterval, calls: Int)] = [
      (120, 2), (240, 3), (480, 4), (900, 5),
    ]
    for step in steps {
      await fixture.clock.advance(by: step.wait - 1)
      await settle()
      #expect(provider.callCount == step.calls - 1)
      await fixture.clock.advance(by: 1)
      try await waitUntil { provider.callCount == step.calls }
    }
  }

  @Test func failureKeepsThePreviousDataAndSuccessResetsTheBackoff() async throws {
    let provider = FakeProvider([
      .success(prModelSample()), .failure(.network), .success(prModelSample()),
    ])
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }

    await fixture.clock.advance(by: 120)
    try await waitUntil { provider.callCount == 2 }
    await settle()
    #expect(model.state == .failed(PRMonitorError.network.description))
    #expect(model.snapshot == prModelSample())
    #expect(fixture.activity("ci") != nil)

    // The failure took one interval (120 s, call 2 at t = 120); the retry at t = 240 succeeds.
    // The next poll is one plain interval later, not a doubled backoff.
    await fixture.clock.advance(by: 120)
    try await waitUntil { provider.callCount == 3 }
    await settle()
    #expect(prModelIsLoaded(model.state))

    await fixture.clock.advance(by: 119)
    await settle()
    #expect(provider.callCount == 3)
    await fixture.clock.advance(by: 1)
    try await waitUntil { provider.callCount == 4 }
  }

  // MARK: Refresh

  @Test func refreshIsIgnoredWhileAPollIsLoading() async throws {
    let gated = GatedProvider(snapshot: makeSnapshot())
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: gated)
    let model = try #require(fixture.model)
    try await waitUntil { gated.startedCount == 1 }

    model.refresh()
    model.refresh()
    await settle()
    #expect(model.state == .loading)
    #expect(gated.startedCount == 1)

    gated.release()
    try await waitUntil { model.snapshot != nil }
    await settle()
    #expect(gated.startedCount == 1)
  }

  @Test func refreshPollsNowWhileSleeping() async throws {
    let provider = FakeProvider(makeSnapshot())
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    try await waitUntil { provider.callCount == 1 }
    try await waitUntil { fixture.clock.sleeperCount == 1 }

    try #require(fixture.model).refresh()
    try await waitUntil { provider.callCount == 2 }
    await settle()
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test func refreshWithoutATokenOnlyExplains() async throws {
    let fixture = try PRModelFixture(secrets: [:])
    let model = try #require(fixture.model)
    model.refresh()
    await settle()

    #expect(model.notice == PRMonitorError.missingToken.description)
    #expect(await fixture.keychain.accessCount == 0)
    #expect(fixture.probe.creations.isEmpty)
  }

  // MARK: Configuration edits

  @Test func repositoryEditsAreDebouncedIntoOnePollWithTheFinalRepositories() async throws {
    let fixture = try PRModelFixture(configuration: prModelConnected())
    let model = try #require(fixture.model)
    try await waitUntil { fixture.probe.creations.count == 1 }

    model.configuration.repositories = "octo/a"
    await fixture.clock.advance(by: 1)
    model.configuration.repositories = "octo/a octo/b"
    await fixture.clock.advance(by: 1)
    model.configuration.repositories = "octo/a, octo/c"
    await fixture.clock.advance(by: 1)
    await settle()
    #expect(fixture.probe.creations.count == 1)

    await fixture.clock.advance(by: 1)
    try await waitUntil { fixture.probe.creations.count == 2 }
    await settle()
    #expect(fixture.probe.creations.count == 2)
    #expect(fixture.probe.creations.last?.options.repositories == ["octo/a", "octo/c"])
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test func intervalChangeReschedulesTheNextPoll() async throws {
    let provider = FakeProvider(makeSnapshot())
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    let model = try #require(fixture.model)
    try await waitUntil { fixture.clock.sleeperCount == 1 }

    model.configuration.refreshInterval = 300
    await fixture.clock.advance(by: 2)
    try await waitUntil { provider.callCount == 2 }
    await settle()

    // The poll at t = 2 s sleeps the new 300 s interval.
    await fixture.clock.advance(by: 299)
    await settle()
    #expect(provider.callCount == 2)
    await fixture.clock.advance(by: 1)
    try await waitUntil { provider.callCount == 3 }
  }

  @Test func togglingTheQueryRestartsWithNewOptions() async throws {
    let fixture = try PRModelFixture(configuration: prModelConnected())
    let model = try #require(fixture.model)
    try await waitUntil { fixture.probe.creations.count == 1 }

    model.configuration.includeAuthored = false
    await fixture.clock.advance(by: 2)
    try await waitUntil { fixture.probe.creations.count == 2 }
    #expect(fixture.probe.creations.last?.options.includeAuthored == false)

    model.configuration.includeReviewRequests = false
    await fixture.clock.advance(by: 2)
    try await waitUntil { fixture.probe.creations.count == 3 }
    #expect(fixture.probe.creations.last?.options.includeReviewRequests == false)
  }

  @Test func editsWithoutATokenOnlyPersist() async throws {
    let fixture = try PRModelFixture(secrets: [:])
    let model = try #require(fixture.model)
    model.configuration.repositories = "octo/x"
    await settle()

    let saved = fixture.store.value(
      PRMonitorConfiguration.self, forKey: PRModelFixture.configurationKey)
    #expect(saved?.repositories == "octo/x")
    #expect(saved?.isConnected == false)
    #expect(fixture.probe.creations.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(await fixture.keychain.accessCount == 0)
  }

  @Test func configurationSurvivesARestart() async throws {
    let store = InMemoryStore()
    let first = try PRModelFixture(store: store)
    let model = try #require(first.model)
    model.configuration.repositories = "octo/a"
    model.configuration.refreshInterval = 300
    model.configuration.includeAuthored = false
    // A restart, not a user's choice: `setEnabled(false)` would persist and disable the plugin.
    first.hub.plugins.shutDown()

    let second = try PRModelFixture(store: store)
    let restored = try #require(second.model).configuration
    #expect(restored.repositories == "octo/a")
    #expect(restored.refreshInterval == 300)
    #expect(!restored.includeAuthored)
  }

  // MARK: Review requests

  @Test func reviewRequestsAreUnreadUntilSeen() async throws {
    let provider = FakeProvider(prModelReviews([1, 2]))
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }
    await settle()
    #expect(model.unreadReviewIDs == ["octo/hello#1", "octo/hello#2"])
    #expect(fixture.activity("reviews")?.content == .text("2 reviews"))

    model.markReviewsSeen()
    await settle()
    #expect(model.unreadReviewIDs.isEmpty)
    #expect(fixture.activity("reviews") == nil)
    #expect(
      fixture.store.value([String].self, forKey: PRModelFixture.seenKey)
        == ["octo/hello#1", "octo/hello#2"])

    // The same requests on the next poll stay seen.
    await fixture.clock.advance(by: 120)
    try await waitUntil { provider.callCount == 2 }
    await settle()
    #expect(model.unreadReviewIDs.isEmpty)
    #expect(fixture.activity("reviews") == nil)
  }

  @Test func onlyANewReviewRequestIsUnreadAfterSeeing() async throws {
    let provider = FakeProvider([
      .success(prModelReviews([1, 2])), .success(prModelReviews([1, 2, 3])),
    ])
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }
    model.markReviewsSeen()

    await fixture.clock.advance(by: 120)
    try await waitUntil { provider.callCount == 2 }
    await settle()
    #expect(model.unreadReviewIDs == ["octo/hello#3"])
    #expect(fixture.activity("reviews")?.content == .text("1 review"))
  }

  @Test func aRequestThatDisappearsAndReturnsIsUnreadAgain() async throws {
    let provider = FakeProvider([
      .success(prModelReviews([1, 2])), .success(prModelReviews([1])),
      .success(prModelReviews([1, 2])),
    ])
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }
    model.markReviewsSeen()

    await fixture.clock.advance(by: 120)
    try await waitUntil { provider.callCount == 2 }
    await settle()
    #expect(model.unreadReviewIDs.isEmpty)

    await fixture.clock.advance(by: 120)
    try await waitUntil { provider.callCount == 3 }
    await settle()
    #expect(model.unreadReviewIDs == ["octo/hello#2"])
    #expect(fixture.activity("reviews")?.content == .text("1 review"))
  }

  @Test func aRestartedPluginRemembersWhatWasSeen() async throws {
    let store = InMemoryStore()
    let first = try PRModelFixture(
      store: store, configuration: prModelConnected(), provider: FakeProvider(prModelReviews([1])))
    let firstModel = try #require(first.model)
    try await waitUntil { firstModel.snapshot != nil }
    firstModel.markReviewsSeen()
    first.hub.plugins.shutDown()

    let second = try PRModelFixture(store: store, provider: FakeProvider(prModelReviews([1])))
    let secondModel = try #require(second.model)
    try await waitUntil { secondModel.snapshot != nil }
    await settle()
    #expect(secondModel.unreadReviewIDs.isEmpty)
    #expect(second.activity("reviews") == nil)
  }

  // MARK: Opening

  @Test func openFailingOpensTheFirstFailingPullRequestThatIsNotDraft() async throws {
    let snapshot = makeSnapshot(authored: [
      makePullRequest(1, ci: .failing, isDraft: true),
      makePullRequest(2, ci: .failing),
      makePullRequest(3, ci: .failing),
    ])
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(snapshot))
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }

    model.openFailing()
    await settle()
    #expect(fixture.opened.urls == [makePullRequest(2, ci: .failing).url])
  }

  @Test func openFailingDoesNothingWhenNothingFails() async throws {
    let snapshot = makeSnapshot(authored: [makePullRequest(1, ci: .passing)])
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(snapshot))
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }

    model.openFailing()
    await settle()
    #expect(fixture.opened.urls.isEmpty)
  }

  @Test func openUnreadReviewOpensOnlyUnreadRequests() async throws {
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(prModelReviews([1, 2])))
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }

    model.openUnreadReview()
    await settle()
    #expect(fixture.opened.urls == [makePullRequest(1, role: .reviewRequested).url])

    model.markReviewsSeen()
    model.openUnreadReview()
    await settle()
    #expect(fixture.opened.urls.count == 1)
  }

  @Test func paletteCommandsOpenTheSameLinks() async throws {
    let snapshot = makeSnapshot(
      authored: [makePullRequest(1, ci: .failing)],
      reviewRequests: [makePullRequest(2, role: .reviewRequested)])
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(snapshot))
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }

    let failing = ContributionID(
      plugin: fixture.pluginID, key: PRActivityPlanner.openFailingCommandKey)
    let review = ContributionID(
      plugin: fixture.pluginID, key: PRActivityPlanner.openReviewCommandKey)
    #expect(fixture.hub.commands.perform(failing))
    #expect(fixture.hub.commands.perform(review))
    await settle()
    #expect(
      fixture.opened.urls == [
        makePullRequest(1, ci: .failing).url, makePullRequest(2, role: .reviewRequested).url,
      ])
  }

  @Test(arguments: [
    "http://github.com/octo/hello/pull/1",
    "https://evil.example/octo/hello/pull/1",
    "https://github.com.evil.example/octo/hello/pull/1",
    "file:///etc/passwd",
  ])
  func openRefusesLinksOutsideGitHubOverHTTPS(_ link: String) async throws {
    let fixture = try PRModelFixture()
    let model = try #require(fixture.model)
    var pullRequest = makePullRequest(1)
    pullRequest.url = try #require(URL(string: link))
    model.open(pullRequest)
    await settle()
    #expect(fixture.opened.urls.isEmpty)
  }

  @Test func openAcceptsAGitHubPullRequestLink() async throws {
    let fixture = try PRModelFixture()
    let model = try #require(fixture.model)
    model.open(makePullRequest(1))
    await settle()
    #expect(fixture.opened.urls == [makePullRequest(1).url])
  }

  // MARK: Live Activities

  @Test func failingCIIsTimeSensitiveAndOffersOpen() async throws {
    let snapshot = makeSnapshot(authored: [makePullRequest(1, ci: .failing)])
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(snapshot))
    try await waitUntil { fixture.activity("ci") != nil }

    let published = try #require(fixture.hub.activities.ranked.first { $0.id.key == "ci" })
    #expect(published.id.plugin == fixture.pluginID)
    #expect(published.activity.title == "CI failing")
    #expect(published.activity.priority == .timeSensitive)
    #expect(published.activity.content == .text("1 failing"))
    #expect(published.activity.action?.commandKey == PRActivityPlanner.openFailingCommandKey)
  }

  @Test func runningCIIsStandard() async throws {
    let snapshot = makeSnapshot(authored: [makePullRequest(1, ci: .pending)])
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(snapshot))
    try await waitUntil { fixture.activity("ci") != nil }

    let activity = try #require(fixture.activity("ci"))
    #expect(activity.title == "CI running")
    #expect(activity.priority == .standard)
  }

  @Test func passingCIIsAmbient() async throws {
    let snapshot = makeSnapshot(authored: [makePullRequest(1, ci: .passing)])
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(snapshot))
    try await waitUntil { fixture.activity("ci") != nil }

    let activity = try #require(fixture.activity("ci"))
    #expect(activity.title == "CI passing")
    #expect(activity.priority == .ambient)
  }

  @Test func greenCIReplacesTheFailingActivity() async throws {
    let provider = FakeProvider([
      .success(makeSnapshot(authored: [makePullRequest(1, ci: .failing)])),
      .success(makeSnapshot(authored: [makePullRequest(1, ci: .passing)])),
    ])
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    try await waitUntil { fixture.activity("ci")?.priority == .timeSensitive }

    await fixture.clock.advance(by: 120)
    try await waitUntil { provider.callCount == 2 }
    await settle()
    let activity = try #require(fixture.activity("ci"))
    #expect(activity.title == "CI passing")
    #expect(activity.priority == .ambient)
  }

  @Test func anEmptySnapshotEndsEveryActivity() async throws {
    let provider = FakeProvider([.success(prModelSample()), .success(makeSnapshot())])
    let fixture = try PRModelFixture(configuration: prModelConnected(), provider: provider)
    try await waitUntil { fixture.activity("ci") != nil && fixture.activity("reviews") != nil }

    await fixture.clock.advance(by: 120)
    try await waitUntil { provider.callCount == 2 }
    await settle()
    #expect(fixture.activity("ci") == nil)
    #expect(fixture.activity("reviews") == nil)
    #expect(fixture.hub.activities.ranked.isEmpty)
  }

  @Test func aFailingDraftAloneCreatesNoCIActivity() async throws {
    let snapshot = makeSnapshot(authored: [makePullRequest(1, ci: .failing, isDraft: true)])
    let fixture = try PRModelFixture(
      configuration: prModelConnected(), provider: FakeProvider(snapshot))
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }
    await settle()

    #expect(fixture.activity("ci") == nil)
    #expect(fixture.hub.activities.ranked.isEmpty)
    model.openFailing()
    await settle()
    #expect(fixture.opened.urls.isEmpty)
  }

  // MARK: GitLab provider isolation

  @Test func keychainItemsForGitHubAndGitLabAreDistinct() {
    #expect(PRMonitorModel.keychainItem != PRMonitorModel.gitlabKeychainItem)
    #expect(PRMonitorModel.keychainItem(for: .github) == PRMonitorModel.keychainItem)
    #expect(PRMonitorModel.keychainItem(for: .gitlab) == PRMonitorModel.gitlabKeychainItem)
    #expect(PRMonitorModel.gitlabKeychainItem.service == "dev.notchhub.gitprmonitor.gitlab")
  }

  @Test func savingAndRemovingGitLabTokenNeverOverwritesGitHubToken() async throws {
    let fixture = try PRModelFixture(
      secrets: [PRMonitorModel.keychainItem: "ghp_KEEP_ME"])
    let model = try #require(fixture.model)
    model.configuration.provider = .gitlab
    await settle()

    #expect(await fixture.keychain.accessCount == 0)
    #expect(fixture.probe.creations.isEmpty)

    model.saveToken("glpat_NEW")
    try await waitUntil { fixture.probe.creations.count == 1 }
    await settle()

    #expect(await fixture.keychain.secrets[PRMonitorModel.keychainItem] == "ghp_KEEP_ME")
    #expect(await fixture.keychain.secrets[PRMonitorModel.gitlabKeychainItem] == "glpat_NEW")
    #expect(fixture.probe.creations.last?.token == "glpat_NEW")
    #expect(fixture.probe.creations.last?.options.provider == .gitlab)

    model.removeToken()
    try await waitUntil { model.notice == "The token is removed." }
    await settle()

    #expect(await fixture.keychain.secrets[PRMonitorModel.keychainItem] == "ghp_KEEP_ME")
    #expect(await fixture.keychain.secrets[PRMonitorModel.gitlabKeychainItem] == nil)
    #expect(!model.configuration.isConnected)
    #expect(model.configuration.connectedProviders == [])
  }

  @Test func switchingToDisconnectedGitLabCancelsInFlightPollAndClearsSnapshot() async throws {
    let gated = GatedProvider(snapshot: prModelSample())
    let fixture = try PRModelFixture(
      configuration: prModelConnected(),
      secrets: [PRMonitorModel.keychainItem: "ghp_ONLY"],
      provider: gated)
    let model = try #require(fixture.model)
    try await waitUntil { gated.startedCount == 1 }
    let accessesBefore = await fixture.keychain.accessCount

    model.configuration.provider = .gitlab
    gated.release()
    await settle()

    #expect(!model.isPolling)
    #expect(model.snapshot == nil)
    #expect(model.state == .idle)
    #expect(fixture.activity("ci") == nil)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(await fixture.keychain.accessCount == accessesBefore)
  }

  @Test func switchingBetweenConnectedProvidersUsesIsolatedTokensAndClearsStaleData() async throws {
    var config = PRMonitorConfiguration()
    config.connectedProviders = [.github, .gitlab]
    let fixture = try PRModelFixture(
      configuration: config,
      secrets: [
        PRMonitorModel.keychainItem: "ghp_GH",
        PRMonitorModel.gitlabKeychainItem: "glpat_GL",
      ],
      provider: FakeProvider(prModelSample()))
    let model = try #require(fixture.model)
    try await waitUntil { model.snapshot != nil }
    #expect(fixture.probe.creations.first?.token == "ghp_GH")

    model.configuration.provider = .gitlab
    #expect(model.snapshot == nil)
    #expect(model.state == .idle)
    try await waitUntil { fixture.probe.creations.count == 2 }
    await settle()
    #expect(fixture.probe.creations[1].token == "glpat_GL")
    #expect(fixture.probe.creations[1].options.provider == .gitlab)

    model.configuration.provider = .github
    try await waitUntil { fixture.probe.creations.count == 3 }
    await settle()
    #expect(fixture.probe.creations[2].token == "ghp_GH")
    #expect(fixture.probe.creations[2].options.provider == .github)
  }

  @Test func changingGitLabHostDisconnectsAndNeverSendsOldTokenToNewHost() async throws {
    var config = PRMonitorConfiguration()
    config.provider = .gitlab
    config.gitlabBaseURL = "https://git.one.example"
    config.isConnected = true
    let fixture = try PRModelFixture(
      configuration: config,
      secrets: [PRMonitorModel.gitlabKeychainItem: "glpat_ONE"],
      provider: FakeProvider(makeSnapshot()))
    let model = try #require(fixture.model)
    try await waitUntil { fixture.probe.creations.count == 1 }

    model.configuration.gitlabBaseURL = "https://git.two.example"
    await fixture.clock.advance(by: 10)
    await settle()

    #expect(!model.configuration.isConnected)
    #expect(!model.isPolling)
    #expect(model.snapshot == nil)
    #expect(model.notice?.contains("GitLab host changed") == true)
    #expect(fixture.probe.creations.count == 1)
  }

  @Test func invalidGitLabBaseURLStopsWithoutKeychainOrNetworkAccess() async throws {
    var config = PRMonitorConfiguration()
    config.provider = .gitlab
    config.gitlabBaseURL = "http://gitlab.example.com"
    config.isConnected = true
    let fixture = try PRModelFixture(
      configuration: config,
      secrets: [PRMonitorModel.gitlabKeychainItem: "glpat_ONE"])
    let model = try #require(fixture.model)
    try await waitUntil { !model.isPolling }

    #expect(model.state == .failed(PRMonitorError.invalidBaseURL.description(for: .gitlab)))
    #expect(await fixture.keychain.accessCount == 0)
    #expect(fixture.probe.creations.isEmpty)
  }

  @Test func openValidatesGitLabLinksAgainstConfiguredHostAndPort() async throws {
    let fixture = try PRModelFixture()
    let model = try #require(fixture.model)
    model.configuration.provider = .gitlab
    model.configuration.gitlabBaseURL = "https://gitlab.corp.example:8443"

    let good = PullRequest(
      ref: PullRequestRef(owner: "org/sub", repository: "app", number: 4),
      title: "MR", author: "alice",
      url: URL(string: "https://gitlab.corp.example:8443/org/sub/app/-/merge_requests/4")!,
      isDraft: false, role: .authored, ci: .passing, hasConflicts: false, updatedAt: nil)
    let badHosts = [
      "https://github.com/octo/hello/pull/1",
      "http://gitlab.corp.example:8443/org/sub/app/-/merge_requests/4",
      "https://gitlab.corp.example/org/sub/app/-/merge_requests/4",
      "https://evil.example/org/sub/app/-/merge_requests/4",
    ]
    for raw in badHosts {
      var bad = good
      bad.url = try #require(URL(string: raw))
      model.open(bad)
    }
    model.open(good)
    await settle()
    #expect(fixture.opened.urls == [good.url])
  }

  @Test func neverConnectedGitLabIsInertAndStopTearsDownCleanly() async throws {
    var idleConfig = PRMonitorConfiguration()
    idleConfig.provider = .gitlab
    let idleFixture = try PRModelFixture(configuration: idleConfig, secrets: [:])
    await settle()
    #expect(await idleFixture.keychain.accessCount == 0)
    #expect(idleFixture.probe.creations.isEmpty)
    #expect(idleFixture.clock.sleeperCount == 0)

    var activeConfig = PRMonitorConfiguration()
    activeConfig.provider = .gitlab
    activeConfig.isConnected = true
    let activeFixture = try PRModelFixture(
      configuration: activeConfig,
      secrets: [PRMonitorModel.gitlabKeychainItem: "glpat_ACTIVE"],
      provider: FakeProvider(prModelSample()))
    try await waitUntil { activeFixture.clock.sleeperCount == 1 }
    activeFixture.hub.plugins.setEnabled(false, for: activeFixture.pluginID)
    await settle()
    #expect(activeFixture.clock.sleeperCount == 0)
    #expect(activeFixture.activity("ci") == nil)
  }
}
