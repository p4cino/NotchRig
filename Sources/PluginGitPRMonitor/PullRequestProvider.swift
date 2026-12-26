import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// What to fetch. Derived from the user's settings.
struct PRFetchOptions: Hashable, Sendable {
  /// `owner/name` entries. Empty means every repository the token can see.
  var repositories: [String] = []
  var includeAuthored = true
  var includeReviewRequests = true
  /// Upper bound per list, which also bounds the number of requests of one poll.
  var maximumPullRequests = 20
}

/// A source of pull requests. GitHub is the only implementation; a GitLab provider is one more
/// conformance, with no change to the model.
protocol PullRequestProvider: Sendable {
  /// Throws `PRMonitorError`, or `CancellationError` when the surrounding task is cancelled.
  func fetchSnapshot(now: Date) async throws -> PullRequestSnapshot
}

/// Sends HTTP requests. Replaceable in tests.
protocol PRHTTPClient: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Keeps no cookies, cache or credentials. Each request has its own session, so an idle plugin
/// holds no connection.
struct URLSessionPRHTTPClient: PRHTTPClient {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 60
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    let session = URLSession(
      configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }

    let (data, response) = try await session.data(for: request)
    guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return (data, response)
  }
}

/// The API never redirects. Following one could send the token to another host.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

/// The clock polling runs on, replaceable in tests.
struct PollClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}

extension String {
  /// Removes every occurrence of `secret`, so an error message can never leak a token that a
  /// server echoed back.
  func redacting(_ secret: String) -> String {
    secret.isEmpty ? self : replacingOccurrences(of: secret, with: "•••")
  }
}
