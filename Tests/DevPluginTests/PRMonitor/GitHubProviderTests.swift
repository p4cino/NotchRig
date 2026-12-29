import DevHubCore
import Foundation
import Synchronization
import Testing

@testable import PluginGitPRMonitor

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// Scripted GitHub API for `GitHubProvider`. Each route answers from its own queue: steps are
// used in order and the last one repeats. A route nobody scripted answers 418, so an unexpected
// request surfaces as a `.server` error instead of passing silently.

private let providerToken = "ghp_SECRET_TOKEN_123"
private let providerNow = Date(timeIntervalSince1970: 1_800_000_000)
private let providerResetSeconds = 1_800_003_600
private let providerReset = Date(timeIntervalSince1970: TimeInterval(providerResetSeconds))

private enum ProviderStep: Sendable {
  case answer(StubPRHTTPClient.Answer)
  case offline
  case urlCancelled
  case cancellation
}

private final class ProviderScript: Sendable {
  private let queues: Mutex<[String: [ProviderStep]]>

  init(_ queues: [String: [ProviderStep]]) {
    self.queues = Mutex(queues)
  }

  func next(_ route: String) -> ProviderStep {
    queues.withLock { (state) -> ProviderStep in
      guard let steps = state[route], let first = steps.first else {
        return .answer(StubPRHTTPClient.Answer(status: 418))
      }
      if steps.count > 1 { state[route] = Array(steps.dropFirst()) }
      return first
    }
  }
}

private func providerReply(
  _ status: Int = 200, body: String = "{}", headers: [String: String] = [:]
) -> ProviderStep {
  .answer(StubPRHTTPClient.Answer(status: status, headers: headers, body: body))
}

/// Merges several route tables. Later tables never override earlier routes.
private func providerScript(_ parts: [String: [ProviderStep]]...) -> ProviderScript {
  ProviderScript(
    parts.reduce(into: [String: [ProviderStep]]()) { $0.merge($1) { first, _ in first } })
}

/// Searches are told apart by their qualifiers; every other request by its path.
private func providerRoute(_ request: URLRequest) -> String {
  let path = request.url?.path ?? ""
  guard path == "/search/issues" else { return path }
  let query = providerQuery(request)["q"] ?? ""
  return query.contains("author:@me") ? "authored" : "review"
}

private func providerQuery(_ request: URLRequest) -> [String: String] {
  let items =
    request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
    ?? []
  return Dictionary(
    items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
}

private func providerTerms(_ query: [String: String]) -> Set<String> {
  Set((query["q"] ?? "").split(separator: " ").map(String.init))
}

private func providerRequests(_ requests: [URLRequest], route: String) -> [URLRequest] {
  requests.filter { providerRoute($0) == route }
}

/// A path inside the fixture repository `octo/hello`.
private func providerPath(_ suffix: String) -> String {
  "/repos/octo/hello/\(suffix)"
}

private func providerAnswer(_ step: ProviderStep) throws -> StubPRHTTPClient.Answer {
  switch step {
  case .answer(let answer): answer
  case .offline: throw URLError(.notConnectedToInternet)
  case .urlCancelled: throw URLError(.cancelled)
  case .cancellation: throw CancellationError()
  }
}

private func providerStub(
  _ script: ProviderScript, onRequest: @escaping @Sendable (URLRequest) -> Void = { _ in }
) -> StubPRHTTPClient {
  StubPRHTTPClient { request in
    onRequest(request)
    return try providerAnswer(script.next(providerRoute(request)))
  }
}

private func providerMake(
  _ script: ProviderScript, options: PRFetchOptions = PRFetchOptions()
) -> (provider: GitHubProvider, stub: StubPRHTTPClient) {
  let stub = providerStub(script)
  return (GitHubProvider(token: providerToken, http: stub, options: options), stub)
}

/// The `PRMonitorError` a poll fails with, or `nil` when it succeeds. Other errors propagate.
private func providerPollError(
  _ provider: GitHubProvider, now: Date = providerNow
) async throws -> PRMonitorError? {
  do {
    _ = try await provider.fetchSnapshot(now: now)
    return nil
  } catch let error as PRMonitorError {
    return error
  }
}

/// Both search routes, each with the given items.
private func providerSearchRoutes(
  authored: [String] = [], review: [String] = []
) -> [String: [ProviderStep]] {
  [
    "authored": [providerReply(body: GitHubFixtures.search(authored))],
    "review": [providerReply(body: GitHubFixtures.search(review))],
  ]
}

/// The three requests that make up one authored pull request.
private func providerDetailRoutes(
  _ number: Int,
  sha: String,
  pull: String? = nil,
  checks: ProviderStep = providerReply(body: GitHubFixtures.checkRuns([])),
  status: ProviderStep = providerReply(body: GitHubFixtures.combinedStatus([]))
) -> [String: [ProviderStep]] {
  [
    providerPath("pulls/\(number)"): [providerReply(body: pull ?? GitHubFixtures.pull(sha: sha))],
    providerPath("commits/\(sha)/check-runs"): [checks],
    providerPath("commits/\(sha)/status"): [status],
  ]
}

private func providerHappyScript() -> ProviderScript {
  providerScript(
    providerSearchRoutes(
      authored: [
        GitHubFixtures.searchItem(1, title: "First"),
        GitHubFixtures.searchItem(2, title: "Second"),
      ],
      review: [GitHubFixtures.searchItem(3, title: "Review me", login: "bob")]),
    providerDetailRoutes(
      1, sha: "aaa111",
      checks: providerReply(body: GitHubFixtures.checkRuns([("completed", "success")]))),
    providerDetailRoutes(2, sha: "bbb222"))
}

/// A poll whose only authored pull request has the given checks, statuses and details.
private func providerAuthoredScript(
  checks: ProviderStep = providerReply(body: GitHubFixtures.checkRuns([])),
  status: ProviderStep = providerReply(body: GitHubFixtures.combinedStatus([])),
  pull: String = GitHubFixtures.pull(sha: "abc123"),
  searchDraft: Bool = false
) -> ProviderScript {
  providerScript(
    providerSearchRoutes(authored: [GitHubFixtures.searchItem(1, isDraft: searchDraft)]),
    providerDetailRoutes(1, sha: "abc123", pull: pull, checks: checks, status: status))
}

private func providerAuthoredPR(
  checks: ProviderStep = providerReply(body: GitHubFixtures.checkRuns([])),
  status: ProviderStep = providerReply(body: GitHubFixtures.combinedStatus([])),
  pull: String = GitHubFixtures.pull(sha: "abc123"),
  searchDraft: Bool = false
) async throws -> PullRequest {
  let (provider, _) = providerMake(
    providerAuthoredScript(
      checks: checks, status: status, pull: pull, searchDraft: searchDraft))
  let snapshot = try await provider.fetchSnapshot(now: providerNow)
  return try #require(snapshot.authored.first)
}

/// Response body of the scale test, which answers every route with plausible JSON.
private func providerScaleBody(_ route: String, authored: String) -> String {
  if route == "authored" { return authored }
  if route == "review" { return GitHubFixtures.search([]) }
  if route.hasSuffix("/status") { return GitHubFixtures.combinedStatus([]) }
  if route.hasSuffix("/check-runs") { return GitHubFixtures.checkRuns([]) }
  // Pull request N gets head SHA 1000 + N in hex, so every SHA is distinct.
  let number = Int(route.split(separator: "/").last ?? "") ?? 0
  return GitHubFixtures.pull(sha: String(number + 1000, radix: 16))
}

struct GitHubProviderTests {
  // MARK: Happy path and request shape

  @Test func happyPathFetchesDetailsOnlyForAuthoredPullRequests() async throws {
    let (provider, stub) = providerMake(providerHappyScript())

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    let paths = await stub.requestedPaths
    #expect(
      paths == [
        "/search/issues",
        providerPath("pulls/1"),
        providerPath("commits/aaa111/check-runs"),
        providerPath("commits/aaa111/status"),
        providerPath("pulls/2"),
        providerPath("commits/bbb222/check-runs"),
        providerPath("commits/bbb222/status"),
        "/search/issues",
      ])

    #expect(
      snapshot.authored.map(\.ref) == [
        PullRequestRef(owner: "octo", repository: "hello", number: 1),
        PullRequestRef(owner: "octo", repository: "hello", number: 2),
      ])
    #expect(snapshot.authored.map(\.title) == ["First", "Second"])
    #expect(snapshot.authored.map(\.ci) == [.passing, .none])
    #expect(snapshot.authored.map(\.hasConflicts) == [false, false])
    #expect(snapshot.authored.map(\.isDraft) == [false, false])
    #expect(snapshot.authored.map(\.role) == [.authored, .authored])

    #expect(snapshot.reviewRequests.count == 1)
    let review = try #require(snapshot.reviewRequests.first)
    #expect(review.ref == PullRequestRef(owner: "octo", repository: "hello", number: 3))
    #expect(review.title == "Review me")
    #expect(review.author == "bob")
    #expect(review.role == .reviewRequested)
    #expect(review.ci == .none)
    #expect(review.hasConflicts == false)
    #expect(review.isDraft == false)
    #expect(review.url.absoluteString == "https://github.com/octo/hello/pull/3")

    #expect(snapshot.fetchedAt == providerNow)
  }

  @Test func everyRequestIsAnAuthenticatedGetToTheAPIHost() async throws {
    let (provider, stub) = providerMake(providerHappyScript())
    _ = try await provider.fetchSnapshot(now: providerNow)

    let requests = await stub.requests
    #expect(requests.count == 8)
    for request in requests {
      let url = try #require(request.url)
      #expect(request.httpMethod == "GET")
      #expect(url.scheme == "https")
      #expect(url.host == "api.github.com")
      #expect(url.port == nil)
      #expect(!url.absoluteString.contains(providerToken))
      #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(providerToken)")
      #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
      #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28")
      #expect(!(request.value(forHTTPHeaderField: "User-Agent") ?? "").isEmpty)
    }
  }

  // MARK: Query building

  @Test func searchQueriesNameEveryRepositoryAndSortByUpdate() async throws {
    let (provider, stub) = providerMake(
      providerScript(providerSearchRoutes()),
      options: PRFetchOptions(
        repositories: ["octo/hello", " octo/other ", " "], maximumPullRequests: 7))
    _ = try await provider.fetchSnapshot(now: providerNow)

    let requests = await stub.requests
    try #require(requests.count == 2)
    let authored = providerQuery(requests[0])
    let review = providerQuery(requests[1])

    let authoredTerms = providerTerms(authored)
    #expect(authoredTerms.isSuperset(of: ["is:pr", "is:open", "author:@me"]))
    #expect(!authoredTerms.contains("review-requested:@me"))
    let reviewTerms = providerTerms(review)
    #expect(reviewTerms.isSuperset(of: ["is:pr", "is:open", "review-requested:@me"]))
    #expect(!reviewTerms.contains("author:@me"))

    for terms in [authoredTerms, reviewTerms] {
      // The blank entry is dropped and the padded one is trimmed.
      #expect(
        Set(terms.filter { $0.hasPrefix("repo:") }) == ["repo:octo/hello", "repo:octo/other"])
    }
    for query in [authored, review] {
      #expect(query["per_page"] == "7")
      #expect(query["sort"] == "updated")
      #expect(query["order"] == "desc")
    }
  }

  // MARK: Options

  @Test func disabledAuthoredListSkipsItsSearchAndDetails() async throws {
    let (provider, stub) = providerMake(
      providerScript(
        providerSearchRoutes(
          authored: [GitHubFixtures.searchItem(1)],
          review: [
            GitHubFixtures.searchItem(3)
          ])),
      options: PRFetchOptions(includeAuthored: false))

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    let requests = await stub.requests
    #expect(requests.count == 1)
    #expect(providerTerms(providerQuery(requests[0])).contains("review-requested:@me"))
    #expect(snapshot.authored.isEmpty)
    #expect(snapshot.reviewRequests.count == 1)
  }

  @Test func disabledReviewListSendsNoReviewSearch() async throws {
    let (provider, stub) = providerMake(
      providerHappyScript(), options: PRFetchOptions(includeReviewRequests: false))

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    let requests = await stub.requests
    #expect(requests.count == 7)
    #expect(providerRequests(requests, route: "review").isEmpty)
    #expect(snapshot.authored.count == 2)
    #expect(snapshot.reviewRequests.isEmpty)
  }

  @Test func disablingBothListsSendsNothing() async throws {
    let (provider, stub) = providerMake(
      ProviderScript([:]),
      options: PRFetchOptions(includeAuthored: false, includeReviewRequests: false))

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    #expect(await stub.requests.isEmpty)
    #expect(snapshot == makeSnapshot(at: providerNow))
  }

  @Test func maximumPullRequestsBoundsEachListAndItsDetailRequests() async throws {
    let (provider, stub) = providerMake(
      providerScript(
        providerSearchRoutes(
          authored: (1...3).map { GitHubFixtures.searchItem($0) },
          review: (4...6).map { GitHubFixtures.searchItem($0) }),
        providerDetailRoutes(1, sha: "aaa111"),
        providerDetailRoutes(2, sha: "bbb222")),
      options: PRFetchOptions(maximumPullRequests: 2))

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    #expect(snapshot.authored.map(\.ref.number) == [1, 2])
    #expect(snapshot.reviewRequests.map(\.ref.number) == [4, 5])
    // Pull request 3 has no scripted route, so any request for it would fail the poll.
    let paths = await stub.requestedPaths
    #expect(!paths.contains(providerPath("pulls/3")))
    #expect(paths.count == 8)
  }

  // MARK: CI, conflicts and draft state

  @Test func failingCheckRunMarksFailing() async throws {
    let pr = try await providerAuthoredPR(
      checks: providerReply(
        body: GitHubFixtures.checkRuns([
          ("completed", "failure"), ("completed", "success"),
        ])))
    #expect(pr.ci == .failing)
  }

  @Test func inProgressCheckRunMarksPending() async throws {
    let pr = try await providerAuthoredPR(
      checks: providerReply(body: GitHubFixtures.checkRuns([("in_progress", nil)])))
    #expect(pr.ci == .pending)
  }

  @Test func completedSuccessfulChecksMarkPassing() async throws {
    let pr = try await providerAuthoredPR(
      checks: providerReply(
        body: GitHubFixtures.checkRuns([
          ("completed", "success"), ("completed", "skipped"), ("completed", "neutral"),
        ])))
    #expect(pr.ci == .passing)
  }

  @Test func legacyStatusErrorMarksFailing() async throws {
    let pr = try await providerAuthoredPR(
      status: providerReply(body: GitHubFixtures.combinedStatus(["success", "error"])))
    #expect(pr.ci == .failing)
  }

  @Test func pendingStatusOutranksPassingCheck() async throws {
    let pr = try await providerAuthoredPR(
      checks: providerReply(body: GitHubFixtures.checkRuns([("completed", "success")])),
      status: providerReply(body: GitHubFixtures.combinedStatus(["pending"])))
    #expect(pr.ci == .pending)
  }

  @Test func noChecksAndNoStatusesMarkNone() async throws {
    let pr = try await providerAuthoredPR()
    #expect(pr.ci == .none)
  }

  @Test func dirtyMergeableStateMarksConflicts() async throws {
    let dirty = try await providerAuthoredPR(
      pull: GitHubFixtures.pull(sha: "abc123", mergeableState: "dirty"))
    let clean = try await providerAuthoredPR(
      pull: GitHubFixtures.pull(sha: "abc123", mergeableState: "clean"))
    #expect(dirty.hasConflicts)
    #expect(!clean.hasConflicts)
  }

  @Test func draftStateComesFromDetailsOrSearch() async throws {
    let detailsDraft = try await providerAuthoredPR(
      pull: GitHubFixtures.pull(sha: "abc123", isDraft: true))
    let searchDraft = try await providerAuthoredPR(searchDraft: true)
    #expect(detailsDraft.isDraft)
    #expect(searchDraft.isDraft)
  }

  // MARK: Soft failures of the check requests

  @Test func forbiddenChecksFallBackToTheCombinedStatus() async throws {
    let pr = try await providerAuthoredPR(
      checks: providerReply(403, body: #"{"message":"Resource not accessible"}"#),
      status: providerReply(body: GitHubFixtures.combinedStatus(["failure"])))
    #expect(pr.ci == .failing)
  }

  @Test func missingChecksFallBackToTheCombinedStatus() async throws {
    let pr = try await providerAuthoredPR(
      checks: providerReply(404),
      status: providerReply(body: GitHubFixtures.combinedStatus(["success"])))
    #expect(pr.ci == .passing)
  }

  @Test func bothSoftFailuresStillReturnThePullRequestWithoutCI() async throws {
    let pr = try await providerAuthoredPR(
      checks: providerReply(403, body: #"{"message":"Forbidden"}"#),
      status: providerReply(404))
    #expect(pr.ci == .none)
    #expect(pr.title == "Fix the thing")
  }

  @Test func unauthorizedChecksAbortThePoll() async throws {
    let (provider, _) = providerMake(providerAuthoredScript(checks: providerReply(401)))
    #expect(try await providerPollError(provider) == PRMonitorError.unauthorized)
  }

  @Test func serverErrorOnChecksAbortsThePoll() async throws {
    let (provider, _) = providerMake(
      providerAuthoredScript(
        checks: providerReply(500, body: #"{"message":"Boom"}"#)))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.server(status: 500, message: "Boom"))
  }

  @Test func transportErrorOnChecksIsNetwork() async throws {
    let (provider, _) = providerMake(providerAuthoredScript(checks: .offline))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.network)
  }

  // MARK: ETag cache

  @Test func cachedETagIsSentAgainAndA304ReusesTheCachedBody() async throws {
    let etag = "\"abc\""
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [providerReply(body: GitHubFixtures.search([]))],
        "review": [
          providerReply(
            body: GitHubFixtures.search([GitHubFixtures.searchItem(3)]),
            headers: ["ETag": etag]),
          providerReply(304, body: ""),
        ],
      ]))

    let first = try await provider.fetchSnapshot(now: providerNow)
    let second = try await provider.fetchSnapshot(now: providerNow)

    let requests = await stub.requests

    let reviews = providerRequests(requests, route: "review")
    try #require(reviews.count == 2)
    #expect(reviews[0].value(forHTTPHeaderField: "If-None-Match") == nil)
    #expect(reviews[1].url == reviews[0].url)
    #expect(reviews[1].value(forHTTPHeaderField: "If-None-Match") == etag)
    #expect(first.reviewRequests.count == 1)
    #expect(second.reviewRequests == first.reviewRequests)
  }

  @Test func newerETagReplacesTheCachedOne() async throws {
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [providerReply(body: GitHubFixtures.search([]))],
        "review": [
          providerReply(
            body: GitHubFixtures.search([GitHubFixtures.searchItem(3, title: "one")]),
            headers: ["ETag": "\"v1\""]),
          providerReply(
            body: GitHubFixtures.search([GitHubFixtures.searchItem(3, title: "two")]),
            headers: ["ETag": "\"v2\""]),
          providerReply(304, body: ""),
        ],
      ]))

    _ = try await provider.fetchSnapshot(now: providerNow)
    let second = try await provider.fetchSnapshot(now: providerNow)
    let third = try await provider.fetchSnapshot(now: providerNow)

    let requests = await stub.requests

    let reviews = providerRequests(requests, route: "review")
    try #require(reviews.count == 3)
    #expect(
      reviews.map { $0.value(forHTTPHeaderField: "If-None-Match") } == [nil, "\"v1\"", "\"v2\""])
    #expect(second.reviewRequests.first?.title == "two")
    #expect(third.reviewRequests.first?.title == "two")
  }

  @Test func responseWithoutETagForgetsTheStaleEntry() async throws {
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [providerReply(body: GitHubFixtures.search([]))],
        "review": [
          providerReply(
            body: GitHubFixtures.search([GitHubFixtures.searchItem(3)]),
            headers: ["ETag": "\"x\""]),
          providerReply(body: GitHubFixtures.search([GitHubFixtures.searchItem(3)])),
        ],
      ]))

    for _ in 0..<3 { _ = try await provider.fetchSnapshot(now: providerNow) }

    let requests = await stub.requests

    let reviews = providerRequests(requests, route: "review")
    try #require(reviews.count == 3)
    #expect(reviews.map { $0.value(forHTTPHeaderField: "If-None-Match") } == [nil, "\"x\"", nil])
  }

  @Test func unexpected304IsRetriedOnceWithoutTheValidator() async throws {
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [providerReply(body: GitHubFixtures.search([]))],
        "review": [
          providerReply(304, body: ""),
          providerReply(body: GitHubFixtures.search([GitHubFixtures.searchItem(3)])),
        ],
      ]))

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    let requests = await stub.requests

    let reviews = providerRequests(requests, route: "review")
    try #require(reviews.count == 2)
    #expect(reviews.map { $0.value(forHTTPHeaderField: "If-None-Match") } == [nil, nil])
    #expect(snapshot.reviewRequests.count == 1)
  }

  @Test func unexpected304TwiceIsUnreadable() async throws {
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [providerReply(body: GitHubFixtures.search([]))],
        "review": [providerReply(304, body: "")],
      ]))

    let error = try await providerPollError(provider)

    #expect(error == PRMonitorError.unreadableResponse)
    #expect(providerRequests(await stub.requests, route: "review").count == 2)
  }

  @Test func etagsAreKeptPerURL() async throws {
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [
          providerReply(body: GitHubFixtures.search([]), headers: ["ETag": "\"A\""]),
          providerReply(304, body: ""),
        ],
        "review": [
          providerReply(
            body: GitHubFixtures.search([GitHubFixtures.searchItem(3)]),
            headers: ["ETag": "\"R\""]),
          providerReply(304, body: ""),
        ],
      ]))

    _ = try await provider.fetchSnapshot(now: providerNow)
    _ = try await provider.fetchSnapshot(now: providerNow)

    let requests = await stub.requests
    let authored = providerRequests(requests, route: "authored")
    let review = providerRequests(requests, route: "review")
    #expect(authored.map { $0.value(forHTTPHeaderField: "If-None-Match") } == [nil, "\"A\""])
    #expect(review.map { $0.value(forHTTPHeaderField: "If-None-Match") } == [nil, "\"R\""])
  }

  @Test func newProviderStartsWithAnEmptyCache() async throws {
    let (first, stub) = providerMake(
      ProviderScript([
        "authored": [providerReply(body: GitHubFixtures.search([]))],
        "review": [
          providerReply(
            body: GitHubFixtures.search([GitHubFixtures.searchItem(3)]),
            headers: ["ETag": "\"abc\""])
        ],
      ]))
    _ = try await first.fetchSnapshot(now: providerNow)

    let second = GitHubProvider(token: providerToken, http: stub, options: PRFetchOptions())
    _ = try await second.fetchSnapshot(now: providerNow)

    let requests = await stub.requests

    let reviews = providerRequests(requests, route: "review")
    try #require(reviews.count == 2)
    #expect(reviews[1].value(forHTTPHeaderField: "If-None-Match") == nil)
  }

  @Test func cacheEvictsTheLeastRecentlyUsedURLsBeyondItsBound() async throws {
    let authoredBody = GitHubFixtures.search(
      (1...100).map { GitHubFixtures.searchItem($0, title: "PR \($0)") })
    // Every answer carries an ETag, and a request that sends one gets 304 back.
    let stub = StubPRHTTPClient { request in
      if request.value(forHTTPHeaderField: "If-None-Match") != nil {
        return .init(status: 304, body: "")
      }
      let route = providerRoute(request)
      return .init(
        status: 200, headers: ["ETag": "\"\(route)\""],
        body: providerScaleBody(route, authored: authoredBody))
    }
    // 1 authored search, 3 URLs per pull request, 1 review search: 302 URLs for a 200 bound.
    let provider = GitHubProvider(
      token: providerToken, http: stub, options: PRFetchOptions(maximumPullRequests: 100))

    let first = try await provider.fetchSnapshot(now: providerNow)
    #expect(first.authored.count == 100)
    let afterFirst = await stub.requests
    try #require(afterFirst.count == 302)
    #expect(afterFirst.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })

    let second = try await provider.fetchSnapshot(now: providerNow)
    #expect(second.authored.count == 100)
    let replay = Array((await stub.requests).dropFirst(302))
    try #require(replay.count == 302)
    // The first URLs of the poll were evicted, so they go out without a validator.
    #expect(replay[0].value(forHTTPHeaderField: "If-None-Match") == nil)
    #expect(replay[1].value(forHTTPHeaderField: "If-None-Match") == nil)
  }

  // MARK: Rate limits

  @Test func snapshotCarriesTheRateLimitOfTheLastResponse() async throws {
    let limit = ["x-ratelimit-remaining": "4999", "x-ratelimit-reset": "\(providerResetSeconds)"]
    let (provider, _) = providerMake(
      ProviderScript([
        "authored": [
          providerReply(
            body: GitHubFixtures.search([]),
            headers: [
              "x-ratelimit-remaining": "5000", "x-ratelimit-reset": "\(providerResetSeconds)",
            ])
        ],
        "review": [providerReply(body: GitHubFixtures.search([]), headers: limit)],
      ]))

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    #expect(snapshot.rateLimit == RateLimit(remaining: 4999, resetAt: providerReset))
  }

  @Test func exhaustedQuotaBlocksTheNextPollWithoutRequests() async throws {
    let exhausted = ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "\(providerResetSeconds)"]
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [providerReply(body: GitHubFixtures.search([]))],
        "review": [providerReply(body: GitHubFixtures.search([]), headers: exhausted)],
      ]))

    let first = try await provider.fetchSnapshot(now: providerNow)
    #expect(first.rateLimit == RateLimit(remaining: 0, resetAt: providerReset))
    let sentBefore = await stub.requests.count

    let blocked = try await providerPollError(provider, now: providerNow)
    #expect(blocked == PRMonitorError.rateLimited(until: providerReset))
    #expect(await stub.requests.count == sentBefore)

    // At the reset time the quota is available again.
    _ = try await provider.fetchSnapshot(now: providerReset)
    #expect(await stub.requests.count > sentBefore)
  }

  @Test func exhaustedQuotaOn403IsRateLimited() async throws {
    let (provider, _) = providerMake(
      ProviderScript([
        "authored": [
          providerReply(
            403, body: #"{"message":"Limit"}"#,
            headers: [
              "x-ratelimit-remaining": "0", "x-ratelimit-reset": "\(providerResetSeconds)",
            ])
        ]
      ]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.rateLimited(until: providerReset))
  }

  @Test func retryAfterOn429IsRateLimitedRelativeToNow() async throws {
    let (provider, _) = providerMake(
      ProviderScript(["authored": [providerReply(429, headers: ["retry-after": "30"])]]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.rateLimited(until: providerNow.addingTimeInterval(30)))
  }

  @Test func secondaryRateLimitOn403UsesRetryAfter() async throws {
    let (provider, _) = providerMake(
      ProviderScript(["authored": [providerReply(403, headers: ["retry-after": "60"])]]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.rateLimited(until: providerNow.addingTimeInterval(60)))
  }

  @Test func plain403IsForbidden() async throws {
    let (provider, _) = providerMake(
      ProviderScript(["authored": [providerReply(403, body: #"{"message":"Forbidden"}"#)]]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.forbidden)
  }

  @Test func rateLimitOnThirdRequestAbortsThePoll() async throws {
    let (provider, stub) = providerMake(
      providerScript(
        providerSearchRoutes(authored: [GitHubFixtures.searchItem(1)]),
        providerDetailRoutes(
          1, sha: "aaa111",
          checks: providerReply(
            403,
            headers: [
              "x-ratelimit-remaining": "0", "x-ratelimit-reset": "\(providerResetSeconds)",
            ]))))

    let error = try await providerPollError(provider)

    #expect(error == PRMonitorError.rateLimited(until: providerReset))
    let paths = await stub.requestedPaths
    #expect(
      paths == [
        "/search/issues", providerPath("pulls/1"), providerPath("commits/aaa111/check-runs"),
      ])
  }

  // MARK: Error mapping

  @Test func unauthorizedSearchMapsTo401() async throws {
    let (provider, _) = providerMake(
      ProviderScript(["authored": [providerReply(401, body: #"{"message":"Bad credentials"}"#)]]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.unauthorized)
  }

  @Test func notFoundSearchMapsTo404() async throws {
    let (provider, _) = providerMake(ProviderScript(["authored": [providerReply(404)]]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.notFound)
  }

  @Test func serverErrorCarriesGitHubsMessage() async throws {
    let (provider, _) = providerMake(
      ProviderScript(["authored": [providerReply(500, body: #"{"message":"Boom"}"#)]]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.server(status: 500, message: "Boom"))
  }

  @Test func serverMessageNeverContainsTheTokenEvenWhenEchoed() async throws {
    let (provider, _) = providerMake(
      ProviderScript([
        "authored": [
          providerReply(500, body: #"{"message":"bad credentials ghp_SECRET_TOKEN_123 rejected"}"#)
        ]
      ]))
    let error = try #require(try await providerPollError(provider))
    guard case .server(_, let message) = error else {
      Issue.record("expected a server error, got \(error)")
      return
    }
    #expect(message == "bad credentials ••• rejected")
    #expect(!message.contains(providerToken))
    #expect(!error.description.contains(providerToken))
    #expect(!String(describing: error).contains(providerToken))
  }

  @Test func serverMessageIsSanitized() async throws {
    let (provider, _) = providerMake(
      ProviderScript([
        "authored": [providerReply(500, body: #"{"message":"line\u0007bell\u001b[31m"}"#)]
      ]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.server(status: 500, message: "linebell[31m"))
  }

  @Test func serverMessageIsTruncated() async throws {
    let long = String(repeating: "x", count: 600)
    let (provider, _) = providerMake(
      ProviderScript(["authored": [providerReply(500, body: #"{"message":"\#(long)"}"#)]]))
    guard case .server(_, let message) = try #require(try await providerPollError(provider)) else {
      Issue.record("expected a server error")
      return
    }
    #expect(message.count == 301)
    #expect(message.hasSuffix("…"))
  }

  @Test func invalidJSONIsUnreadable() async throws {
    let (provider, _) = providerMake(
      ProviderScript(["authored": [providerReply(body: "not json")]]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.unreadableResponse)
  }

  @Test func searchWithoutItemsIsUnreadable() async throws {
    let (provider, _) = providerMake(
      ProviderScript(["authored": [providerReply(body: #"{"total_count":0}"#)]]))
    let error = try await providerPollError(provider)
    #expect(error == PRMonitorError.unreadableResponse)
  }

  @Test func transportErrorIsNetworkAndLeaksNeitherTokenNorURL() async throws {
    let (provider, _) = providerMake(ProviderScript(["authored": [.offline]]))
    let error = try #require(try await providerPollError(provider))
    #expect(error == PRMonitorError.network)
    #expect(!String(describing: error).contains(providerToken))
    #expect(!error.description.contains("api.github.com"))
  }

  @Test func cancelledURLErrorIsCancellation() async throws {
    let (provider, _) = providerMake(ProviderScript(["authored": [.urlCancelled]]))
    await #expect(throws: CancellationError.self) {
      try await provider.fetchSnapshot(now: providerNow)
    }
  }

  @Test func cancellationErrorFromTheTransportIsNotWrapped() async throws {
    let (provider, _) = providerMake(ProviderScript(["authored": [.cancellation]]))
    await #expect(throws: CancellationError.self) {
      try await provider.fetchSnapshot(now: providerNow)
    }
  }

  // MARK: Untrusted data

  @Test func hitOutsideGitHubIsDroppedBeforeAnyDetailRequest() async throws {
    let foreign =
      #"""
      {"number":5,"title":"Evil","draft":false,
       "html_url":"https://evil.example/octo/hello/pull/5",
       "repository_url":"https://api.github.com/repos/octo/hello",
       "user":{"login":"me"},"pull_request":{}}
      """#
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [providerReply(body: GitHubFixtures.search([foreign]))],
        "review": [providerReply(body: GitHubFixtures.search([]))],
      ]))

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    #expect(snapshot.authored.isEmpty)
    #expect(await stub.requestedPaths == ["/search/issues", "/search/issues"])
  }

  @Test func nonHexHeadSHAIsUnreadableAndNeverReachesARequest() async throws {
    let (provider, stub) = providerMake(
      providerAuthoredScript(pull: GitHubFixtures.pull(sha: "../../orgs/evil")))

    let error = try await providerPollError(provider)

    #expect(error == PRMonitorError.unreadableResponse)
    #expect(await stub.requestedPaths.allSatisfy { !$0.contains("commits") })
  }

  @Test func ownerWithDotDotNeverReachesARequestPath() async throws {
    let (provider, stub) = providerMake(
      ProviderScript([
        "authored": [
          providerReply(
            body: GitHubFixtures.search([
              GitHubFixtures.searchItem(1, repository: "../hello")
            ]))
        ],
        "review": [providerReply(body: GitHubFixtures.search([]))],
      ]))

    let snapshot = try await provider.fetchSnapshot(now: providerNow)

    #expect(snapshot.authored.isEmpty)
    #expect(await stub.requestedPaths.allSatisfy { !$0.contains("..") })
  }

  // MARK: Cancellation

  /// Cancels the poll while its first detail request is in flight. The next pull request must
  /// not be sent, because the loop checks for cancellation before each one.
  @Test func cancellationDuringAPollStopsBeforeTheNextPullRequest() async throws {
    let stub = providerStub(providerHappyScript()) { request in
      if request.url?.path == providerPath("pulls/1") {
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    let provider = GitHubProvider(
      token: providerToken, http: stub, options: PRFetchOptions())

    let task = Task { try await provider.fetchSnapshot(now: providerNow) }
    let outcome = await task.result

    guard case .failure(let error) = outcome else {
      Issue.record("the cancelled poll should not succeed")
      return
    }
    #expect(error is CancellationError)
    #expect(!(await stub.requestedPaths).contains(providerPath("pulls/2")))
  }
}
