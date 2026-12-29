import Foundation
import NotchHTTP

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// What to fetch. Derived from the user's settings.
struct PRFetchOptions: Hashable, Sendable {
  /// `owner/name` (GitHub) or `group/subgroup/project` (GitLab) entries. Empty means every
  /// repository/project the token can see.
  var repositories: [String] = []
  var includeAuthored = true
  var includeReviewRequests = true
  /// Upper bound per list, which also bounds the number of requests of one poll.
  var maximumPullRequests = 20
  var provider: PRProviderKind = .github
  var gitlabBaseURL: String = PRMonitorConfiguration.defaultGitLabBaseURL
}

/// A source of pull or merge requests (GitHub or GitLab).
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
  private static let defaultMaxResponseBytes = 10 * 1024 * 1024
  private let maxResponseBytes: Int

  init(maxResponseBytes: Int? = nil) {
    self.maxResponseBytes = maxResponseBytes ?? Self.defaultMaxResponseBytes
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let policy = NotchHTTPPolicy(
      redirectPolicy: .refuse,
      maxResponseBytes: maxResponseBytes,
      requestTimeout: 30,
      resourceTimeout: 60
    )
    do {
      return try await NotchHTTPClient.send(request, policy: policy)
    } catch NotchHTTPError.responseTooLarge {
      throw PRMonitorError.unreadableResponse
    } catch NotchHTTPError.invalidResponse {
      throw URLError(.badServerResponse)
    }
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
