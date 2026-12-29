import Foundation
import Synchronization

@testable import PluginWeather

/// A scripted HTTP client. Replies come from a queue; when it is empty the fallback answers.
/// `.hold` keeps a request open until `release` is called, and keeps it open when the caller is
/// cancelled, so tests can prove that the model, not the client, drops late answers.
final class FakeWeatherHTTP: WeatherHTTPClient, Sendable {
  enum Reply: Sendable {
    case response(WeatherHTTPResponse)
    case failure(any Error)
    case hold
  }

  private struct State {
    var requests: [WeatherHTTPRequest] = []
    var maxBytes: [Int] = []
    var queue: [Reply] = []
    var held: [CheckedContinuation<Result<WeatherHTTPResponse, any Error>, Never>] = []
  }

  private let state = Mutex(State())
  private let fallback: Reply

  init(fallback: Reply = .response(.ok(WeatherFixtures.berlin))) {
    self.fallback = fallback
  }

  var requests: [WeatherHTTPRequest] { state.withLock { $0.requests } }
  var requestCount: Int { state.withLock { $0.requests.count } }
  var heldCount: Int { state.withLock { $0.held.count } }
  var maxBytesSeen: [Int] { state.withLock { $0.maxBytes } }

  func enqueue(_ replies: Reply...) {
    state.withLock { $0.queue.append(contentsOf: replies) }
  }

  /// Answers every held request.
  func release(_ result: Result<WeatherHTTPResponse, any Error>) {
    let held = state.withLock { state in
      defer { state.held = [] }
      return state.held
    }
    for continuation in held { continuation.resume(returning: result) }
  }

  func send(_ request: WeatherHTTPRequest, maxBytes: Int) async throws -> WeatherHTTPResponse {
    let reply = state.withLock { state -> Reply in
      state.requests.append(request)
      state.maxBytes.append(maxBytes)
      return state.queue.isEmpty ? fallback : state.queue.removeFirst()
    }
    switch reply {
    case .response(let response):
      return response
    case .failure(let error):
      throw error
    case .hold:
      let result = await withCheckedContinuation { continuation in
        state.withLock { $0.held.append(continuation) }
      }
      return try result.get()
    }
  }
}

extension WeatherHTTPResponse {
  static func ok(_ body: String, url: URL? = nil) -> Self {
    Self(status: 200, url: url, body: Data(body.utf8))
  }

  static func status(_ status: Int, headers: [String: String] = [:], body: String = "") -> Self {
    Self(status: status, headers: headers, body: Data(body.utf8))
  }
}

/// A scripted location stack. It never touches CoreLocation.
@MainActor
final class FakeLocationProvider: LocationProvider {
  var authorization: LocationAuthorization = .authorized
  var fix: Result<LocationFix, any Error> = .success(
    LocationFix(latitude: 52.520008, longitude: 13.404954))
  /// While `true` the prompt stays open until `answerPrompt()` or `cancel()`.
  var holdsPrompt = false
  var holdsFix = false
  /// A provider that ignores `cancel()` and delivers anyway, to prove the model drops the answer.
  var ignoresCancel = false

  private(set) var authorizationRequests = 0
  private(set) var fixRequests = 0
  private(set) var cancelCount = 0
  private var pendingPrompt: CheckedContinuation<LocationAuthorization, Never>?
  private var pendingFix: CheckedContinuation<LocationFix, any Error>?

  func requestAuthorization() async -> LocationAuthorization {
    authorizationRequests += 1
    guard holdsPrompt else { return authorization }
    return await withCheckedContinuation { pendingPrompt = $0 }
  }

  func requestFix() async throws -> LocationFix {
    fixRequests += 1
    guard holdsFix else { return try fix.get() }
    return try await withCheckedThrowingContinuation { pendingFix = $0 }
  }

  func answerPrompt() {
    pendingPrompt?.resume(returning: authorization)
    pendingPrompt = nil
  }

  func deliverFix() {
    pendingFix?.resume(with: fix)
    pendingFix = nil
  }

  func cancel() {
    cancelCount += 1
    guard !ignoresCancel else { return }
    pendingPrompt?.resume(returning: .undetermined)
    pendingPrompt = nil
    pendingFix?.resume(throwing: CancellationError())
    pendingFix = nil
  }
}

@MainActor
final class WeatherOpenedURLs {
  private(set) var urls: [URL] = []

  func record(_ url: URL) {
    urls.append(url)
  }
}
