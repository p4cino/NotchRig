import DevHubCore
import Foundation
import Synchronization
import Testing

@testable import PluginGitPRMonitor

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private let glToken = "glpat_SECRET_GITLAB_TOKEN_987"
private let glNow = Date(timeIntervalSince1970: 1_800_000_000)
private let glResetSeconds = 1_800_001_200
private let glReset = Date(timeIntervalSince1970: TimeInterval(glResetSeconds))
private let glDefaultBase = URL(string: "https://gitlab.com")!
private let glEnterpriseBase = URL(string: "https://gitlab.corp.example:8443")!

private func glUserJSON(id: Int = 42, username: String = "alice") -> String {
  #"{"id":\#(id),"username":"\#(username)"}"#
}

private func glMRJSON(
  iid: Int,
  project: String = "org/team/app",
  title: String = "Merge request",
  authorID: Int = 42,
  authorUsername: String = "alice",
  baseURL: String = "https://gitlab.com",
  draft: Bool = false,
  hasConflicts: Bool = false,
  pipelineStatus: String? = "success",
  reviewers: [(Int, String)] = []
) -> String {
  let pipeline = pipelineStatus.map { #"{"status":"\#($0)"}"# } ?? "null"
  let reviewerJSON =
    reviewers
    .map { id, username in #"{"id":\#(id),"username":"\#(username)"}"# }
    .joined(separator: ",")
  return """
    {
      "iid": \(iid),
      "title": "\(title)",
      "draft": \(draft),
      "has_conflicts": \(hasConflicts),
      "author": {"id": \(authorID), "username": "\(authorUsername)"},
      "reviewers": [\(reviewerJSON)],
      "references": {"full": "\(project)!\(iid)"},
      "source_branch": "feat/x",
      "target_branch": "main",
      "web_url": "\(baseURL)/\(project)/-/merge_requests/\(iid)",
      "head_pipeline": \(pipeline),
      "updated_at": "2026-12-26T18:02:24Z"
    }
    """
}

private func glQuery(_ request: URLRequest) -> [String: String] {
  let items =
    request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
    ?? []
  return Dictionary(
    items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
}

/// Custom HTTP client allowing custom response URLs and `Content-Length` headers.
private actor CustomURLHTTPClient: PRHTTPClient {
  private(set) var requests: [URLRequest] = []
  private let handler: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

  init(_ handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
    self.handler = handler
  }

  func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    return try handler(request)
  }
}

private func glPollError(
  _ provider: GitLabProvider, now: Date = glNow
) async throws -> PRMonitorError? {
  do {
    _ = try await provider.fetchSnapshot(now: now)
    return nil
  } catch let error as PRMonitorError {
    return error
  }
}

struct GitLabProviderTests {
  // MARK: Request shape and happy path

  @Test func fetchesUserAuthoredAndReviewMRsOnPinnedEnterpriseHost() async throws {
    let stub = StubPRHTTPClient { request in
      let path = request.url?.path ?? ""
      let query = glQuery(request)
      if path == "/api/v4/user" {
        return .init(body: glUserJSON(id: 42, username: "alice"))
      }
      if path == "/api/v4/merge_requests", query["scope"] == "created_by_me" {
        return .init(
          body:
            "[\(glMRJSON(iid: 1, title: "My MR", baseURL: glEnterpriseBase.absoluteString, pipelineStatus: "failed"))]"
        )
      }
      if path == "/api/v4/merge_requests", query["reviewer_id"] == "42" {
        return .init(
          body:
            "[\(glMRJSON(iid: 2, title: "Review me", authorID: 9, authorUsername: "bob", baseURL: glEnterpriseBase.absoluteString, reviewers: [(42, "alice")]))]"
        )
      }
      return .init(status: 418, body: "{}")
    }
    let provider = GitLabProvider(
      token: glToken, baseURL: glEnterpriseBase, http: stub, options: PRFetchOptions())

    let snapshot = try await provider.fetchSnapshot(now: glNow)
    let requests = await stub.requests
    #expect(requests.count == 3)
    for request in requests {
      let url = try #require(request.url)
      #expect(request.httpMethod == "GET")
      #expect(url.scheme == "https")
      #expect(url.host == "gitlab.corp.example")
      #expect(url.port == 8443)
      #expect(!url.absoluteString.contains(glToken))
      #expect(request.value(forHTTPHeaderField: "PRIVATE-TOKEN") == glToken)
      #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
      #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
      #expect(!(request.value(forHTTPHeaderField: "User-Agent") ?? "").isEmpty)
    }
    #expect(snapshot.authored.map(\.ref.id) == ["org/team/app#1"])
    #expect(snapshot.authored.first?.ci == .failing)
    #expect(snapshot.authored.first?.role == .authored)
    #expect(snapshot.reviewRequests.map(\.ref.id) == ["org/team/app#2"])
    #expect(snapshot.reviewRequests.first?.role == .reviewRequested)

    // Second poll reuses cached `/api/v4/user`.
    _ = try await provider.fetchSnapshot(now: glNow)
    #expect(await stub.requests.count == 5)
  }

  @Test func projectScopedQueriesPercentEncodeNestedPathsOnceAndPartitionRoles() async throws {
    let stub = StubPRHTTPClient { request in
      let rawPath =
        request.url.flatMap {
          URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath
        }
        ?? ""
      if rawPath == "/api/v4/user" {
        return .init(body: glUserJSON(id: 42, username: "alice"))
      }
      if rawPath == "/api/v4/projects/group%2Fsubgroup%2Fservice/merge_requests" {
        let authored = glMRJSON(
          iid: 10, project: "group/subgroup/service", title: "Authored", authorID: 42)
        let review = glMRJSON(
          iid: 11, project: "group/subgroup/service", title: "To review", authorID: 99,
          authorUsername: "bob", reviewers: [(42, "alice")])
        let unrelated = glMRJSON(
          iid: 12, project: "group/subgroup/service", title: "Other", authorID: 88,
          authorUsername: "carol")
        return .init(body: "[\(authored),\(review),\(unrelated)]")
      }
      return .init(status: 418, body: "{}")
    }
    let options = PRFetchOptions(
      repositories: ["group/subgroup/service", "GROUP/SUBGROUP/SERVICE"],
      maximumPullRequests: 5,
      provider: .gitlab,
      gitlabBaseURL: glDefaultBase.absoluteString)
    let provider = GitLabProvider(
      token: glToken, baseURL: glDefaultBase, http: stub, options: options)

    let snapshot = try await provider.fetchSnapshot(now: glNow)
    let requests = await stub.requests
    // Authored and review-requested are two server-filtered queries per project: filtering the
    // twenty most recently updated merge requests on the client hid the user's own ones.
    #expect(requests.count == 3)
    let projectURL = try #require(requests[1].url)
    let components = try #require(URLComponents(url: projectURL, resolvingAgainstBaseURL: false))
    #expect(
      components.percentEncodedPath == "/api/v4/projects/group%2Fsubgroup%2Fservice/merge_requests")
    #expect(!components.percentEncodedPath.contains("%252F"))
    #expect(glQuery(requests[1])["state"] == "opened")
    #expect(glQuery(requests[1])["per_page"] == "5")
    #expect(glQuery(requests[1])["author_id"] == "42")
    #expect(glQuery(requests[1])["scope"] == "all")
    #expect(glQuery(requests[2])["reviewer_id"] == "42")
    #expect(snapshot.authored.map(\.ref.id) == ["group/subgroup/service#10"])
    #expect(snapshot.reviewRequests.map(\.ref.id) == ["group/subgroup/service#11"])
  }

  @Test func respectsIncludeFlagsAndMaximumPullRequests() async throws {
    let stub = StubPRHTTPClient { request in
      let path = request.url?.path ?? ""
      if path == "/api/v4/user" {
        return .init(body: glUserJSON())
      }
      let items = (1...5).map { glMRJSON(iid: $0) }.joined(separator: ",")
      return .init(body: "[\(items)]")
    }
    let authoredOnly = GitLabProvider(
      token: glToken, baseURL: glDefaultBase, http: stub,
      options: PRFetchOptions(
        includeAuthored: true, includeReviewRequests: false, maximumPullRequests: 2))
    let snapshot = try await authoredOnly.fetchSnapshot(now: glNow)
    #expect(snapshot.authored.count == 2)
    #expect(snapshot.reviewRequests.isEmpty)
    #expect(await stub.requests.count == 2)

    let disabledBoth = StubPRHTTPClient()
    let emptyProvider = GitLabProvider(
      token: glToken, baseURL: glDefaultBase, http: disabledBoth,
      options: PRFetchOptions(includeAuthored: false, includeReviewRequests: false))
    let empty = try await emptyProvider.fetchSnapshot(now: glNow)
    #expect(empty.authored.isEmpty && empty.reviewRequests.isEmpty)
    #expect(await disabledBoth.requests.isEmpty)
  }

  // MARK: Security and validation guards

  @Test(arguments: [
    "http://gitlab.com",
    "https://user:pass@gitlab.com",
    "https://gitlab.com/api/v4",
    "https://gitlab.com?x=1",
    "https://localhost",
    "https://127.0.0.1",
  ])
  func invalidBaseURLRefusesBeforeAnyRequest(_ raw: String) async throws {
    let stub = StubPRHTTPClient()
    let provider = GitLabProvider(
      token: glToken, baseURL: URL(string: raw), http: stub, options: PRFetchOptions())
    #expect(try await glPollError(provider) == .invalidBaseURL)
    #expect(await stub.requests.isEmpty)
  }

  @Test func allInvalidRepositoriesFailClosedWithoutNetwork() async throws {
    let stub = StubPRHTTPClient()
    let provider = GitLabProvider(
      token: glToken, baseURL: glDefaultBase, http: stub,
      options: PRFetchOptions(repositories: ["../evil", "single"]))
    #expect(try await glPollError(provider) == .invalidRepositories)
    #expect(await stub.requests.isEmpty)
  }

  @Test(arguments: [
    "https://evil.example/api/v4/user",
    "http://gitlab.com/api/v4/user",
    "https://gitlab.com:8443/api/v4/user",
  ])
  func refusesResponseFromMismatchedHostSchemeOrPort(_ responseURLString: String) async throws {
    let responseURL = try #require(URL(string: responseURLString))
    let client = CustomURLHTTPClient { _ in
      let response = try #require(
        HTTPURLResponse(
          url: responseURL, statusCode: 200, httpVersion: nil, headerFields: [:]))
      return (Data(glUserJSON().utf8), response)
    }
    let provider = GitLabProvider(
      token: glToken, baseURL: glDefaultBase, http: client, options: PRFetchOptions())
    #expect(try await glPollError(provider) == .unreadableResponse)
  }

  @Test func refusesOversizedBodyAndExpectedContentLength() async throws {
    let oversizedBody = String(repeating: "a", count: GitLabProvider.maximumResponseBytes + 1)
    let bigBodyStub = StubPRHTTPClient { _ in .init(body: oversizedBody) }
    let bigBodyProvider = GitLabProvider(
      token: glToken, baseURL: glDefaultBase, http: bigBodyStub, options: PRFetchOptions())
    #expect(try await glPollError(bigBodyProvider) == .unreadableResponse)

    let bigHeaderClient = CustomURLHTTPClient { request in
      let url = try #require(request.url)
      let response = try #require(
        HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: nil,
          headerFields: ["Content-Length": String(GitLabProvider.maximumResponseBytes + 1)]))
      return (Data(glUserJSON().utf8), response)
    }
    let bigHeaderProvider = GitLabProvider(
      token: glToken, baseURL: glDefaultBase, http: bigHeaderClient, options: PRFetchOptions())
    #expect(try await glPollError(bigHeaderProvider) == .unreadableResponse)
  }

  // MARK: Error mapping and redaction

  @Test func maps401And403And404And429Cleanly() async throws {
    let unauthorized = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: StubPRHTTPClient { _ in .init(status: 401, body: #"{"message":"401 Unauthorized"}"#) },
      options: PRFetchOptions())
    #expect(try await glPollError(unauthorized) == .unauthorized)

    let forbidden = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: StubPRHTTPClient { _ in .init(status: 403, body: #"{"message":"Forbidden"}"#) },
      options: PRFetchOptions())
    #expect(try await glPollError(forbidden) == .forbidden)

    let notFound = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: StubPRHTTPClient { _ in .init(status: 404, body: #"{"message":"Not Found"}"#) },
      options: PRFetchOptions())
    #expect(try await glPollError(notFound) == .notFound)

    let rateLimited429 = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: StubPRHTTPClient { _ in
        .init(status: 429, headers: ["Retry-After": "45"], body: "{}")
      },
      options: PRFetchOptions())
    #expect(
      try await glPollError(rateLimited429)
        == .rateLimited(until: glNow.addingTimeInterval(45)))

    let rateLimited403 = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: StubPRHTTPClient { _ in
        .init(
          status: 403,
          headers: ["RateLimit-Remaining": "0", "RateLimit-Reset": "\(glResetSeconds)"],
          body: "{}")
      },
      options: PRFetchOptions())
    #expect(try await glPollError(rateLimited403) == .rateLimited(until: glReset))
  }

  @Test func redactsTokenFromServerErrorBeforeTruncating() async throws {
    let padding = String(repeating: "x", count: 295)
    let echoed = #"{"message":"\#(padding)\#(glToken) tail"}"#
    let provider = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: StubPRHTTPClient { _ in .init(status: 500, body: echoed) },
      options: PRFetchOptions())
    let error = try #require(try await glPollError(provider))
    guard case .server(500, let message) = error else {
      Issue.record("expected 500 server error, got \(error)")
      return
    }
    #expect(!message.contains(glToken))
    #expect(!message.contains("glpat_"))
    #expect(!error.description(for: .gitlab).contains(glToken))
    #expect(!String(describing: error).contains(glToken))
  }

  @Test func exhaustedRateLimitHeaderBlocksNextPollUntilReset() async throws {
    let stub = StubPRHTTPClient { request in
      let headers = ["RateLimit-Remaining": "0", "RateLimit-Reset": "\(glResetSeconds)"]
      if request.url?.path == "/api/v4/user" {
        return .init(headers: headers, body: glUserJSON())
      }
      return .init(headers: headers, body: "[]")
    }
    let provider = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: stub,
      options: PRFetchOptions(includeAuthored: true, includeReviewRequests: false))

    let error = try await glPollError(provider, now: glNow)
    // First call hits `/api/v4/user` and sets rateLimit remaining = 0; second call refuses locally.
    #expect(error == .rateLimited(until: glReset))
    #expect(await stub.requests.count == 1)
  }

  @Test func networkAndCancellationErrorsMapProperly() async throws {
    let offline = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: StubPRHTTPClient { _ in throw URLError(.notConnectedToInternet) },
      options: PRFetchOptions())
    let error = try #require(try await glPollError(offline))
    #expect(error == .network)
    #expect(!error.description(for: .gitlab).contains(glToken))
    #expect(!error.description(for: .gitlab).contains("gitlab.com"))

    let cancelled = GitLabProvider(
      token: glToken, baseURL: glDefaultBase,
      http: StubPRHTTPClient { _ in throw URLError(.cancelled) },
      options: PRFetchOptions())
    await #expect(throws: CancellationError.self) {
      try await cancelled.fetchSnapshot(now: glNow)
    }
  }
}
