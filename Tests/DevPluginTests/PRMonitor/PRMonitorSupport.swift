import Foundation
import Synchronization
import Testing

@testable import PluginGitPRMonitor

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// Shared fakes and fixtures of the pull request monitor tests.

/// Answers requests from a closure and records them. The closure may throw to simulate a
/// transport failure.
actor StubPRHTTPClient: PRHTTPClient {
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

  func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    let answer = try answer(request)
    let url = try #require(request.url)
    let response = try #require(
      HTTPURLResponse(
        url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers))
    return (Data(answer.body.utf8), response)
  }

  /// Paths and queries of the requests so far, in order.
  var requestedPaths: [String] {
    requests.compactMap { $0.url?.path }
  }
}

/// Replays results, one per call; the last one repeats. Counts calls and records the arguments.
final class FakeProvider: PullRequestProvider {
  private struct State {
    var results: [Result<PullRequestSnapshot, PRMonitorError>]
    var calls = 0
  }

  private let state: Mutex<State>

  init(_ results: [Result<PullRequestSnapshot, PRMonitorError>]) {
    state = Mutex(State(results: results))
  }

  convenience init(_ snapshot: PullRequestSnapshot) {
    self.init([.success(snapshot)])
  }

  var callCount: Int { state.withLock { $0.calls } }

  func fetchSnapshot(now: Date) async throws -> PullRequestSnapshot {
    let result = state.withLock { state in
      let index = min(state.calls, state.results.count - 1)
      state.calls += 1
      return state.results[index]
    }
    return try result.get()
  }
}

/// Blocks inside `fetchSnapshot` until `release()`, so a test can disable the plugin while a poll
/// is in flight. Cancellation ends the wait with `CancellationError`.
final class GatedProvider: PullRequestProvider {
  private let snapshot: PullRequestSnapshot
  private let stream: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation
  private let started = Mutex(0)

  init(snapshot: PullRequestSnapshot) {
    self.snapshot = snapshot
    (stream, continuation) = AsyncStream.makeStream()
  }

  var startedCount: Int { started.withLock { $0 } }

  func release() {
    continuation.yield()
  }

  func fetchSnapshot(now: Date) async throws -> PullRequestSnapshot {
    started.withLock { $0 += 1 }
    for await _ in stream { break }
    try Task.checkCancellation()
    return snapshot
  }
}

// MARK: Domain fixtures

let fixtureDate = Date(timeIntervalSinceReferenceDate: 0)

func makePullRequest(
  _ number: Int = 1,
  repository: String = "octo/hello",
  title: String = "Fix the thing",
  role: PullRequestRole = .authored,
  ci: CIState = .passing,
  isDraft: Bool = false,
  hasConflicts: Bool = false
) -> PullRequest {
  let parts = repository.split(separator: "/").map(String.init)
  let ref = PullRequestRef(owner: parts[0], repository: parts[1], number: number)
  return PullRequest(
    ref: ref, title: title, author: "me",
    url: URL(string: "https://github.com/\(repository)/pull/\(number)")!,
    isDraft: isDraft, role: role, ci: ci, hasConflicts: hasConflicts, updatedAt: nil)
}

func makeSnapshot(
  authored: [PullRequest] = [],
  reviewRequests: [PullRequest] = [],
  rateLimit: RateLimit? = nil,
  at date: Date = fixtureDate
) -> PullRequestSnapshot {
  PullRequestSnapshot(
    authored: authored, reviewRequests: reviewRequests, fetchedAt: date, rateLimit: rateLimit)
}

// MARK: GitHub JSON fixtures

enum GitHubFixtures {
  static func searchItem(
    _ number: Int, repository: String = "octo/hello", title: String = "Fix the thing",
    login: String = "me", isDraft: Bool = false
  ) -> String {
    """
    {"number":\(number),"title":"\(title)","draft":\(isDraft),
     "html_url":"https://github.com/\(repository)/pull/\(number)",
     "repository_url":"https://api.github.com/repos/\(repository)",
     "user":{"login":"\(login)"},"updated_at":"2026-12-26T18:02:24Z","pull_request":{}}
    """
  }

  static func search(_ items: [String]) -> String {
    #"{"total_count":\#(items.count),"items":[\#(items.joined(separator: ","))]}"#
  }

  static func pull(
    sha: String = "0123abcd", mergeableState: String = "clean", isDraft: Bool = false
  ) -> String {
    #"{"head":{"sha":"\#(sha)"},"mergeable_state":"\#(mergeableState)","draft":\#(isDraft)}"#
  }

  /// Each run is `(status, conclusion)`; a `nil` conclusion is omitted.
  static func checkRuns(_ runs: [(String, String?)]) -> String {
    let items = runs.map { status, conclusion in
      conclusion.map { #"{"status":"\#(status)","conclusion":"\#($0)"}"# }
        ?? #"{"status":"\#(status)"}"#
    }
    return #"{"total_count":\#(runs.count),"check_runs":[\#(items.joined(separator: ","))]}"#
  }

  static func combinedStatus(_ states: [String]) -> String {
    let items = states.map { #"{"state":"\#($0)"}"# }
    // GitHub says "pending" for a commit without statuses; the parser must not trust that.
    let overall = states.isEmpty ? "pending" : states[0]
    return
      #"{"state":"\#(overall)","total_count":\#(states.count),"statuses":[\#(items.joined(separator: ","))]}"#
  }
}
