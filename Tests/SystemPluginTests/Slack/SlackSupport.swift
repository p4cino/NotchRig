import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Observation
import PluginKeychain
import Synchronization
import Testing

@testable import PluginSlack

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// Shared fakes and fixtures of the Slack tests. None of them touches the network, the Keychain or
// the user's home folder.

let slackToken = "xoxp-1234567890-SECRETSECRET-abcdef"

// MARK: HTTP

/// Answers requests from a closure and records them. The closure may throw to simulate a
/// transport failure.
actor SlackStubHTTPClient: SlackHTTPClient {
  struct Answer: Sendable {
    var status = 200
    var headers: [String: String] = [:]
    var body = #"{"ok":true}"#
    /// The URL the answer claims to come from; the request's own when `nil`.
    var from: URL?
  }

  private(set) var requests: [URLRequest] = []
  private let answer: @Sendable (URLRequest) throws -> Answer

  init(answer: @escaping @Sendable (URLRequest) throws -> Answer = { _ in Answer() }) {
    self.answer = answer
  }

  init(body: String, status: Int = 200, headers: [String: String] = [:]) {
    self.init { _ in Answer(status: status, headers: headers, body: body) }
  }

  func send(_ request: URLRequest, maxBytes: Int) throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    let answer = try answer(request)
    let url = try #require(answer.from ?? request.url)
    let response = try #require(
      HTTPURLResponse(
        url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers))
    return (Data(answer.body.utf8), response)
  }
}

/// The body of a recorded request as text.
func slackBody(_ request: URLRequest) -> String {
  request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
}

/// The decoded value of one form field of a recorded request.
func slackField(_ name: String, in request: URLRequest) -> String? {
  for pair in slackBody(request).split(separator: "&") {
    let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    if parts.first.map(String.init) == name, parts.count == 2 {
      return String(parts[1]).removingPercentEncoding
    }
  }
  return nil
}

struct SlackLeakyError: Error, CustomStringConvertible {
  let description: String
}

// MARK: Fixtures

func slackMention(
  _ number: Int, at timestamp: Double, author: String = "U2", handle: String = "alice",
  kind: SlackMention.Kind = .channel, text: String = "hello"
) -> SlackMention {
  SlackMention(
    id: "C1:\(number)", kind: kind, channelName: kind == .channel ? "general" : "",
    authorID: author, authorHandle: handle, preview: text, timestamp: timestamp,
    permalink: nil)
}

let slackIdentity = SlackIdentity(userID: "U1", userName: "me", teamName: "Acme")

// MARK: Service

/// Holds callers of `wait()` until `open()`; after that nobody waits.
final class SlackGate: Sendable {
  private let stream: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation
  private let counters = Mutex((waiting: 0, isOpen: false))

  init() { (stream, continuation) = AsyncStream.makeStream() }

  var waiting: Int { counters.withLock { $0.waiting } }

  func wait() async {
    let isOpen = counters.withLock { state -> Bool in
      if !state.isOpen { state.waiting += 1 }
      return state.isOpen
    }
    if isOpen { return }
    for await _ in stream { break }
  }

  func open() {
    let count = counters.withLock { state -> Int in
      state.isOpen = true
      defer { state.waiting = 0 }
      return state.waiting
    }
    for _ in 0..<count { continuation.yield() }
  }
}

/// Replays results, one per call; the last one repeats. Records every call.
final class SlackFakeService: SlackService {
  struct State {
    var identity: Result<SlackIdentity, SlackError> = .success(slackIdentity)
    var mentionResults: [Result<[SlackMention], SlackError>] = [.success([])]
    var names: [String: String] = [:]
    var nameError: SlackError?
    var statusError: SlackError?
    var presenceError: SlackError?
    var statusGate: SlackGate?
    var authenticateCalls = 0
    var mentionCalls = 0
    var tokens: [String] = []
    var nameCalls: [String] = []
    var statuses: [SlackStatus] = []
    var presences: [SlackPresence] = []
  }

  private let state = Mutex(State())

  init(mentions: [Result<[SlackMention], SlackError>] = [.success([])]) {
    state.withLock { $0.mentionResults = mentions }
  }

  convenience init(mentions: [SlackMention]) {
    self.init(mentions: [.success(mentions)])
  }

  func set(_ update: (inout State) -> Void) { state.withLock { update(&$0) } }
  func read<Value>(_ get: (State) -> Value) -> Value { state.withLock { get($0) } }

  var mentionCalls: Int { read(\.mentionCalls) }
  var authenticateCalls: Int { read(\.authenticateCalls) }
  var statuses: [SlackStatus] { read(\.statuses) }
  var presences: [SlackPresence] { read(\.presences) }
  var requestCount: Int {
    read { $0.authenticateCalls + $0.mentionCalls + $0.nameCalls.count + $0.statuses.count }
  }

  func authenticate(token: String) async throws -> SlackIdentity {
    try state.withLock { state in
      state.authenticateCalls += 1
      state.tokens.append(token)
      return try state.identity.get()
    }
  }

  func mentions(token: String, userID: String) async throws -> [SlackMention] {
    try state.withLock { state in
      let index = min(state.mentionCalls, state.mentionResults.count - 1)
      state.mentionCalls += 1
      state.tokens.append(token)
      return try state.mentionResults[index].get()
    }
  }

  func displayName(token: String, userID: String) async throws -> String {
    try state.withLock { state in
      state.nameCalls.append(userID)
      if let error = state.nameError { throw error }
      guard let name = state.names[userID] else { throw SlackError.api(code: "user_not_found") }
      return name
    }
  }

  func setStatus(token: String, status: SlackStatus) async throws {
    if let gate = state.withLock({ $0.statusGate }) { await gate.wait() }
    try state.withLock { state in
      state.tokens.append(token)
      if let error = state.statusError { throw error }
      state.statuses.append(status)
    }
  }

  func setPresence(token: String, presence: SlackPresence) async throws {
    try state.withLock { state in
      state.tokens.append(token)
      if let error = state.presenceError { throw error }
      state.presences.append(presence)
    }
  }
}

/// A service whose `mentions` waits for `release()`, so a test can stop the plugin while a
/// request is in flight. It answers even when cancelled, as a service that ignores cancellation.
final class SlackGatedService: SlackService {
  private let stream: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation
  private let counters = Mutex((started: 0, finished: 0))
  private let result: [SlackMention]

  init(result: [SlackMention]) {
    self.result = result
    (stream, continuation) = AsyncStream.makeStream()
  }

  var startedCount: Int { counters.withLock { $0.started } }
  var finishedCount: Int { counters.withLock { $0.finished } }
  func release() { continuation.yield() }

  func authenticate(token: String) async throws -> SlackIdentity { slackIdentity }

  func mentions(token: String, userID: String) async throws -> [SlackMention] {
    counters.withLock { $0.started += 1 }
    for await _ in stream { break }
    counters.withLock { $0.finished += 1 }
    return result
  }

  func displayName(token: String, userID: String) async throws -> String { "Name" }
  func setStatus(token: String, status: SlackStatus) async throws {}
  func setPresence(token: String, presence: SlackPresence) async throws {}
}

// MARK: Keychain

/// A Keychain that refuses every request.
struct SlackRefusingKeychain: KeychainStore {
  func secret(for item: KeychainItem) async throws -> String? {
    throw KeychainError.system(status: -128)
  }
  func setSecret(_ secret: String, for item: KeychainItem) async throws {
    throw KeychainError.system(status: -128)
  }
  func removeSecret(for item: KeychainItem) async throws {}
}

// MARK: Calls

/// A call signal the test flips by hand. Observable, like the Meeting Status model it stands for.
@MainActor
@Observable
final class SlackFakeCall {
  /// `nil` stands for "no detector".
  var isInCall: Bool? = false
  var reads = 0

  func read() -> Bool? {
    reads += 1
    return isInCall
  }
}

// MARK: Hub

/// A hub with the plugin registered on a fake clock.
@MainActor
final class SlackFixture {
  static let configurationKey = "plugin.dev.notchrig.slack.configuration"
  static let seenKey = "plugin.dev.notchrig.slack.seen"

  let store: InMemoryStore
  let hub: NotchRig
  let keychain: any KeychainStore
  let memoryKeychain: InMemoryKeychain?
  let clock: TestClock
  let service: any SlackService
  let fake: SlackFakeService?
  let pluginID = SlackPlugin.manifest.id

  /// `hasToken` seeds both the configuration flag and the Keychain, like a user who set up the
  /// plugin earlier.
  init(
    hasToken: Bool = true,
    alerts: Bool = false,
    seen: Double? = nil,
    service: any SlackService = SlackFakeService(),
    keychain: (any KeychainStore)? = nil,
    callStatus: Bool = false,
    call: SlackFakeCall? = nil
  ) throws {
    let store = InMemoryStore()
    var configuration = SlackConfiguration()
    configuration.hasToken = hasToken
    configuration.mentionAlertsEnabled = alerts
    configuration.callStatusEnabled = callStatus
    configuration.callPresetID = callStatus ? configuration.presets.first?.id : nil
    try store.setValue(configuration, forKey: Self.configurationKey)
    if let seen { try store.setValue(SlackSeenState(timestamp: seen), forKey: Self.seenKey) }
    let testClock = TestClock()
    let memory =
      keychain == nil
      ? InMemoryKeychain(hasToken ? [SlackModel.keychainItem: slackToken] : [:]) : nil
    let keychain: any KeychainStore = keychain ?? memory!
    let hub = NotchRig(store: store)
    let slackClock = SlackClock(now: { testClock.now }, sleep: { try await testClock.sleep($0) })
    try hub.plugins.register(SlackPlugin.self) {
      SlackPlugin(
        keychain: keychain, service: service, clock: slackClock,
        isInCall: { call?.read() ?? nil })
    }
    hub.plugins.setEnabled(true, for: SlackPlugin.manifest.id)
    self.store = store
    self.hub = hub
    self.keychain = keychain
    self.memoryKeychain = memory
    self.clock = testClock
    self.service = service
    self.fake = service as? SlackFakeService
  }

  /// How often the plugin touched the default Keychain.
  var keychainAccesses: Int {
    get async { await memoryKeychain?.accessCount ?? 0 }
  }

  /// The token in the default Keychain.
  var storedToken: String? {
    get async { await memoryKeychain?.secrets[SlackModel.keychainItem] }
  }

  var model: SlackModel? {
    (hub.plugins.activePlugin(pluginID) as? SlackPlugin)?.model
  }

  /// The plugin's alert, as the notch ranks it.
  var activity: LiveActivity? {
    hub.activities.ranked.first {
      $0.id == ContributionID(plugin: pluginID, key: SlackActivityPlanner.key)
    }?.activity
  }

  /// The wall-clock time of the fake clock, as Slack's timestamps count it.
  var epoch: Double { clock.now.timeIntervalSince1970 }

  var storedText: String {
    store.storage.values.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
  }
}
