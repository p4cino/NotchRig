import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import Synchronization
import Testing

@testable import PluginAIQuota

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// Shared fakes and fixtures of the AI quota tests. None of them touches the network, the Keychain
// or the user's home folder.

let quotaNow = Date(timeIntervalSince1970: 1_798_000_000)  // 2026-12-23, so the month is December.
let quotaSecret = "sk-ant-admin01-SECRETSECRET"

/// Answers requests from a closure and records them. The closure may throw to simulate a
/// transport failure.
actor StubQuotaHTTPClient: QuotaHTTPClient {
  struct Answer: Sendable {
    var status = 200
    var headers: [String: String] = [:]
    var body = "{}"
  }

  private(set) var requests: [URLRequest] = []
  private let answer: @Sendable (URLRequest) throws -> Answer

  init(answer: @escaping @Sendable (URLRequest) throws -> Answer = { _ in Answer() }) {
    self.answer = answer
  }

  init(json: String, status: Int = 200, headers: [String: String] = [:]) {
    self.init { _ in Answer(status: status, headers: headers, body: json) }
  }

  func send(_ request: URLRequest, maxBytes: Int) throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    let answer = try answer(request)
    let url = try #require(request.url)
    let response = try #require(
      HTTPURLResponse(
        url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers))
    return (Data(answer.body.utf8), response)
  }
}

/// A reading with one window per `(id, percent)`.
func quotaReading(
  _ provider: QuotaProviderID = .claude, _ percents: [Int], resetsAt: Date? = nil,
  at date: Date = quotaNow
) -> QuotaReading {
  QuotaReading(
    windows: percents.enumerated().map { index, percent in
      QuotaWindow(
        id: index == 0 ? "month" : "window\(index)", label: "Limit \(index)",
        usedFraction: Double(percent) / 100, resetsAt: resetsAt)
    }, fetchedAt: date)
}

/// Replays results, one per call; the last one repeats. Counts calls.
final class ScriptedQuotaProvider: QuotaProvider {
  private struct State {
    var results: [Result<QuotaReading, QuotaError>]
    var calls = 0
  }

  let id: QuotaProviderID
  let minimumInterval: TimeInterval = 300
  private let state: Mutex<State>

  init(_ id: QuotaProviderID, _ results: [Result<QuotaReading, QuotaError>]) {
    self.id = id
    state = Mutex(State(results: results))
  }

  convenience init(_ id: QuotaProviderID, percent: Int) {
    self.init(id, [.success(quotaReading(id, [percent]))])
  }

  var callCount: Int { state.withLock { $0.calls } }

  func fetch(now: Date) async throws -> QuotaReading {
    let result = state.withLock { state in
      let index = min(state.calls, state.results.count - 1)
      state.calls += 1
      return state.results[index]
    }
    return try result.get()
  }
}

/// Throws an error that is not a `QuotaError` and whose text contains a secret.
struct LeakyError: Error, CustomStringConvertible {
  let description: String
}

struct LeakyProvider: QuotaProvider {
  let id: QuotaProviderID
  let minimumInterval: TimeInterval = 300
  let leak: String

  func fetch(now: Date) async throws -> QuotaReading {
    throw LeakyError(description: "Request to https://api.example/?key=\(leak) failed")
  }
}

/// Blocks inside `fetch` until `release()`, so a test can disable the plugin while a request is in
/// flight. With `honorsCancellation` the wait ends with `CancellationError`; without it the
/// provider answers anyway, as a provider that ignores cancellation would.
final class GatedQuotaProvider: QuotaProvider {
  let id: QuotaProviderID
  let minimumInterval: TimeInterval = 300
  private let reading: QuotaReading
  private let honorsCancellation: Bool
  private let stream: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation
  private let counters = Mutex((started: 0, cancelled: 0, finished: 0))

  init(_ id: QuotaProviderID = .claude, percent: Int = 95, honorsCancellation: Bool = true) {
    self.id = id
    self.reading = quotaReading(id, [percent])
    self.honorsCancellation = honorsCancellation
    (stream, continuation) = AsyncStream.makeStream()
  }

  var startedCount: Int { counters.withLock { $0.started } }
  var cancelledCount: Int { counters.withLock { $0.cancelled } }
  var finishedCount: Int { counters.withLock { $0.finished } }

  func release() { continuation.yield() }

  func fetch(now: Date) async throws -> QuotaReading {
    counters.withLock { $0.started += 1 }
    for await _ in stream { break }
    if Task.isCancelled {
      counters.withLock { $0.cancelled += 1 }
      if honorsCancellation { throw CancellationError() }
    }
    counters.withLock { $0.finished += 1 }
    return reading
  }
}

/// A Keychain whose reads wait for `release()`.
actor GatedKeychain: KeychainStore {
  private(set) var readCount = 0
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private let secrets: [KeychainItem: String]

  init(_ secrets: [KeychainItem: String]) { self.secrets = secrets }

  func secret(for item: KeychainItem) async -> String? {
    readCount += 1
    await withCheckedContinuation { waiters.append($0) }
    return secrets[item]
  }

  func setSecret(_ secret: String, for item: KeychainItem) {}
  func removeSecret(for item: KeychainItem) {}

  func release() {
    for waiter in waiters { waiter.resume() }
    waiters = []
  }
}

/// A Keychain that refuses every request.
struct RefusingKeychain: KeychainStore {
  func secret(for item: KeychainItem) async throws -> String? {
    throw KeychainError.system(status: -128)
  }
  func setSecret(_ secret: String, for item: KeychainItem) async throws {
    throw KeychainError.system(status: -128)
  }
  func removeSecret(for item: KeychainItem) async throws {}
}

/// Records each provider the factory creates and hands out the provider the test set.
final class QuotaProviderProbe: Sendable {
  struct Creation: Equatable, Sendable {
    let provider: QuotaProviderID
    let credential: String?
  }

  private struct State {
    var creations: [Creation] = []
    var providers: [QuotaProviderID: any QuotaProvider]
  }

  private let state: Mutex<State>

  init(_ providers: [QuotaProviderID: any QuotaProvider]) {
    state = Mutex(State(providers: providers))
  }

  var creations: [Creation] { state.withLock { $0.creations } }

  func set(_ provider: any QuotaProvider) {
    state.withLock { $0.providers[provider.id] = provider }
  }

  var factory: AIQuotaModel.ProviderFactory {
    { [self] id, _, credential in
      state.withLock { state in
        state.creations.append(Creation(provider: id, credential: credential))
        return state.providers[id]
      }
    }
  }
}

func quotaItem(_ provider: QuotaProviderID) -> KeychainItem {
  AIQuotaModel.keychainItem(for: provider)!
}

/// A configuration in which the given providers are enabled and complete.
func quotaConfiguration(
  claude: Bool = false, copilot: Bool = false, codex: Bool = false, cursor: Bool = false
) -> AIQuotaConfiguration {
  var configuration = AIQuotaConfiguration()
  if claude {
    configuration.claude.isEnabled = true
    configuration.claude.hasCredential = true
    configuration.claude.monthlyBudgetUSD = 100
  }
  if copilot {
    configuration.copilot.isEnabled = true
    configuration.copilot.hasCredential = true
    configuration.copilot.username = "octocat"
    configuration.copilot.monthlyAllowance = 10
  }
  if codex {
    configuration.codex.isEnabled = true
    configuration.codex.logDirectory = "/tmp/codex-sessions"
  }
  if cursor {
    configuration.cursor.isEnabled = true
    configuration.cursor.projectsDirectory = "/tmp/cursor-projects"
    configuration.cursor.monthlyTokenBudget = 1_000_000
  }
  return configuration
}

/// A hub with the plugin registered on a fake clock. A configured provider polls at once.
@MainActor
final class AIQuotaFixture {
  static let configurationKey = "plugin.dev.notchhub.aiquota.configuration"
  static let alertsKey = "plugin.dev.notchhub.aiquota.alerts"

  let store: InMemoryStore
  let hub: NotchHub
  let keychain: any KeychainStore
  /// The default Keychain, when the test did not bring its own.
  let memoryKeychain: InMemoryKeychain?
  let clock: TestClock
  let probe: QuotaProviderProbe
  let pluginID = AIQuotaPlugin.manifest.id

  init(
    store: InMemoryStore = InMemoryStore(),
    configuration: AIQuotaConfiguration? = nil,
    keychain: (any KeychainStore)? = nil,
    providers: [any QuotaProvider] = []
  ) throws {
    // Seeded before registration, so the first start already sees a configured plugin.
    if let configuration {
      try store.setValue(configuration, forKey: Self.configurationKey)
    }
    let testClock = TestClock()
    let probe = QuotaProviderProbe(Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) }))
    let memory =
      keychain == nil
      ? InMemoryKeychain(
        Dictionary(
          uniqueKeysWithValues: [QuotaProviderID.claude, .copilot].map {
            (quotaItem($0), quotaSecret)
          }))
      : nil
    let keychain: any KeychainStore = keychain ?? memory!
    let hub = NotchHub(store: store)
    let quotaClock = QuotaClock(now: { testClock.now }, sleep: { try await testClock.sleep($0) })
    try hub.plugins.register(AIQuotaPlugin.self) {
      AIQuotaPlugin(keychain: keychain, makeProvider: probe.factory, clock: quotaClock)
    }
    hub.plugins.setEnabled(true, for: AIQuotaPlugin.manifest.id)
    self.store = store
    self.hub = hub
    self.keychain = keychain
    self.memoryKeychain = memory
    self.clock = testClock
    self.probe = probe
  }

  var model: AIQuotaModel? {
    (hub.plugins.activePlugin(pluginID) as? AIQuotaPlugin)?.model
  }

  /// The plugin's activity with `key`, as the notch ranks it.
  func activity(_ key: String = AIQuotaActivityPlanner.warningKey) -> LiveActivity? {
    hub.activities.ranked.first { $0.id == ContributionID(plugin: pluginID, key: key) }?.activity
  }
}

extension AIQuotaFixture {
  /// Waits until `provider` was fetched `count` times **and** that poll is over: its result is
  /// applied and its loop is asleep again (or ended). Both happen in one main-actor job, so a test
  /// that moves the clock next cannot move it before the next sleeper exists. Waiting for the call
  /// count alone returns while the poll is still under way, because the count goes up when the
  /// fetch starts.
  func waitForPoll(_ provider: ScriptedQuotaProvider, call count: Int) async throws {
    try await waitUntil { provider.callCount >= count }
    try await waitUntil { self.model?.state(of: provider.id).status != .loading }
  }
}
