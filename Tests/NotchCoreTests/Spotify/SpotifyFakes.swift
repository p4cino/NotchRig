import Foundation
import NotchPluginSDK
import PluginKeychain
import PluginMediaCore

@testable import PluginSpotify

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

let spotifyTestClientID = "0123456789abcdef0123456789abcdef"

/// What the test runs "in the browser": a canned answer per request path.
actor SpotifyFakeHTTP: SpotifyHTTPClient {
  struct Answer: Sendable {
    var status = 200
    var body = Data()
    var headers: [String: String] = [:]
    var finalURL: URL?
    var failure: URLError.Code?
  }

  private(set) var requests: [URLRequest] = []
  private var answers: [String: [Answer]] = [:]
  private var lastAnswers: [String: Answer] = [:]
  private var isHolding: Set<String> = []

  func enqueue(_ path: String, _ answer: Answer) {
    answers[path, default: []].append(answer)
  }

  func enqueue(_ path: String, status: Int = 200, json: String, headers: [String: String] = [:]) {
    enqueue(path, Answer(status: status, body: Data(json.utf8), headers: headers))
  }

  /// Keeps answers to `path` back until `release()`.
  func hold(_ path: String) { isHolding.insert(path) }

  func release() {
    isHolding.removeAll()
  }

  func requests(to path: String) -> [URLRequest] {
    requests.filter { $0.url?.path == path }
  }

  func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    let path = request.url?.path ?? ""
    while isHolding.contains(path) {
      try await Task.sleep(for: .milliseconds(5))
    }
    try Task.checkCancellation()
    // Answers are used in order; the last one repeats.
    let answer: Answer
    if var queue = answers[path], !queue.isEmpty {
      answer = queue.removeFirst()
      answers[path] = queue
      lastAnswers[path] = answer
    } else if let last = lastAnswers[path] {
      answer = last
    } else {
      throw URLError(.cannotConnectToHost)
    }
    if let failure = answer.failure { throw URLError(failure) }
    let url = answer.finalURL ?? request.url ?? URL(fileURLWithPath: "/")
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)
    else { throw URLError(.badServerResponse) }
    return (answer.body, response)
  }
}

actor SpotifyFakeKeychain: KeychainStore {
  private(set) var secrets: [KeychainItem: String] = [:]
  private(set) var readCount = 0
  private(set) var writeCount = 0
  private(set) var removeCount = 0
  var failsReads = false
  var failsWrites = false

  init(_ initial: [KeychainItem: String] = [:]) {
    secrets = initial
  }

  func failReads(_ value: Bool) { failsReads = value }
  func failWrites(_ value: Bool) { failsWrites = value }

  func secret(for item: KeychainItem) throws -> String? {
    readCount += 1
    if failsReads { throw KeychainError.system(status: -25293) }
    return secrets[item]
  }

  func setSecret(_ secret: String, for item: KeychainItem) throws {
    writeCount += 1
    if failsWrites { throw KeychainError.system(status: -25293) }
    secrets[item] = secret
  }

  func removeSecret(for item: KeychainItem) throws {
    removeCount += 1
    if failsWrites { throw KeychainError.system(status: -25293) }
    secrets[item] = nil
  }

  var storedTokens: SpotifyTokens? {
    secrets[KeychainSpotifyTokenStore.item].flatMap {
      try? JSONDecoder().decode(SpotifyTokens.self, from: Data($0.utf8))
    }
  }
}

struct SpotifyFakeRandom: SpotifyRandomSource {
  var failing = false
  var zeros = false

  func randomBytes(count: Int) throws -> [UInt8] {
    if failing { throw SpotifyError.randomUnavailable }
    return (0..<count).map { zeros ? 0 : UInt8(($0 * 7 + count) % 251 + 1) }
  }
}

@MainActor
final class SpotifyFakeSession: SpotifyCallbackSession {
  let redirectURI = "http://127.0.0.1:50123/callback"
  private(set) var closeCount = 0
  private(set) var rejected = 0
  private var isFinished = false
  private var waiter: CheckedContinuation<URL, any Error>?
  private var accepts: (@Sendable (URL) -> Bool)?
  var isWaiting: Bool { waiter != nil }

  func callback(accepting accepts: @escaping @Sendable (URL) -> Bool) async throws -> URL {
    try await withTaskCancellationHandler {
      try await wait(accepts)
    } onCancel: {
      Task { @MainActor in self.close() }
    }
  }

  private func wait(_ accepts: @escaping @Sendable (URL) -> Bool) async throws -> URL {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<URL, any Error>) in
      if closeCount > 0 || isFinished {
        continuation.resume(throwing: CancellationError())
        return
      }
      self.accepts = accepts
      waiter = continuation
    }
  }

  /// A browser request to the callback. `true` when this attempt took it as its answer.
  @discardableResult
  func deliver(_ query: String) -> Bool {
    guard let waiter, let accepts,
      let url = URL(string: "http://127.0.0.1:50123/callback?\(query)"),
      accepts(url)
    else {
      rejected += 1
      return false
    }
    self.waiter = nil
    isFinished = true
    waiter.resume(returning: url)
    return true
  }

  func close() {
    closeCount += 1
    accepts = nil
    if let waiter {
      self.waiter = nil
      waiter.resume(throwing: CancellationError())
    }
  }
}

@MainActor
final class SpotifyFakeListener: SpotifyCallbackListener {
  private(set) var sessions: [SpotifyFakeSession] = []
  var failure: SpotifyError?

  var session: SpotifyFakeSession? { sessions.last }

  func open() async throws -> any SpotifyCallbackSession {
    if let failure { throw failure }
    let session = SpotifyFakeSession()
    sessions.append(session)
    return session
  }
}

@MainActor
final class SpotifyOpenedURLs {
  private(set) var urls: [URL] = []
  var canOpen = true

  func open(_ url: URL) -> Bool {
    urls.append(url)
    return canOpen
  }

  /// The `state` the browser would send back.
  var state: String? {
    urls.last.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
      .queryItems?.first { $0.name == "state" }?.value
  }
}

func spotifyTokenJSON(
  access: String = "access-1", refresh: String? = "refresh-1", expiresIn: Int = 3600,
  type: String = "Bearer"
) -> String {
  var fields = [
    "\"access_token\":\"\(access)\"", "\"token_type\":\"\(type)\"", "\"expires_in\":\(expiresIn)",
    "\"scope\":\"user-read-playback-state user-read-currently-playing\"",
  ]
  if let refresh { fields.append("\"refresh_token\":\"\(refresh)\"") }
  return "{\(fields.joined(separator: ","))}"
}

func spotifyQueueJSON(_ titles: [String]) -> String {
  let items = titles.enumerated().map { index, title in
    """
    {"type":"track","uri":"spotify:track:\(String(format: "%022d", index))","name":"\(title)",\
    "artists":[{"name":"Band"}],"album":{"name":"Record"},"duration_ms":180000}
    """
  }
  return "{\"currently_playing\":null,\"queue\":[\(items.joined(separator: ","))]}"
}

actor SpotifyFakeTokenStore: SpotifyTokenStore {
  private(set) var tokens: SpotifyTokens?
  private(set) var saves: [SpotifyTokens?] = []
  var failsSaves = false

  init(_ tokens: SpotifyTokens? = nil) {
    self.tokens = tokens
  }

  func failSaves(_ value: Bool) { failsSaves = value }

  func load() -> SpotifyTokens? { tokens }

  func save(_ tokens: SpotifyTokens?) throws {
    if failsSaves { throw SpotifyError.keychain }
    saves.append(tokens)
    self.tokens = tokens
  }
}
