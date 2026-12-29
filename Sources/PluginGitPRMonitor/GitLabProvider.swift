import DevHubCore
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// GitLab REST API v4 provider pinned to a single validated HTTPS host.
///
/// Sends the PAT only in `PRIVATE-TOKEN`, refuses redirects (via `URLSessionPRHTTPClient`),
/// verifies response URLs remain on the configured host/port, caps response sizes, and redacts
/// the token from every error message.
actor GitLabProvider: PullRequestProvider {
  /// Caps buffered JSON responses to protect memory against misbehaving or hostile servers.
  static let maximumResponseBytes = 2 * 1024 * 1024

  private static let projectPathAllowed = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")

  private let token: String
  private let baseURL: URL?
  private let http: any PRHTTPClient
  private let options: PRFetchOptions
  private var cachedUser: GitLabParser.CurrentUser?
  private var rateLimit: RateLimit?

  init(token: String, baseURL: URL?, http: any PRHTTPClient, options: PRFetchOptions) {
    self.token = token
    self.baseURL = baseURL.flatMap {
      PRMonitorConfiguration.validatedGitLabBaseURL($0.absoluteString)
    }
    self.http = http
    self.options = options
  }

  func fetchSnapshot(now: Date) async throws -> PullRequestSnapshot {
    guard let baseURL else {
      throw PRMonitorError.invalidBaseURL
    }
    guard options.includeAuthored || options.includeReviewRequests, pageLimit > 0 else {
      return PullRequestSnapshot.empty(at: now)
    }

    let rawRepositories = options.repositories
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }

    let projectPaths: [String]
    if rawRepositories.isEmpty {
      projectPaths = []
    } else {
      var seen: Set<String> = []
      projectPaths =
        rawRepositories
        .filter { PRMonitorConfiguration.isValidRepository($0, provider: .gitlab) }
        .filter { seen.insert($0.lowercased()).inserted }
      guard !projectPaths.isEmpty else {
        throw PRMonitorError.invalidRepositories
      }
    }

    let user = try await fetchCurrentUser(baseURL: baseURL, now: now)

    var authored: [PullRequest] = []
    var reviewRequests: [PullRequest] = []

    if projectPaths.isEmpty {
      if options.includeAuthored {
        let json = try await get(
          baseURL: baseURL,
          percentEncodedPath: "/api/v4/merge_requests",
          query: [
            URLQueryItem(name: "state", value: "opened"),
            URLQueryItem(name: "scope", value: "created_by_me"),
            URLQueryItem(name: "order_by", value: "updated_at"),
            URLQueryItem(name: "sort", value: "desc"),
            URLQueryItem(name: "per_page", value: String(perPage)),
          ],
          now: now)
        let parsed = try GitLabParser.mergeRequests(from: json, role: .authored, baseURL: baseURL)
        authored = Array(parsed.map(\.pullRequest).prefix(pageLimit))
      }
      if options.includeReviewRequests {
        let json = try await get(
          baseURL: baseURL,
          percentEncodedPath: "/api/v4/merge_requests",
          query: [
            URLQueryItem(name: "state", value: "opened"),
            URLQueryItem(name: "scope", value: "all"),
            URLQueryItem(name: "reviewer_id", value: String(user.id)),
            URLQueryItem(name: "order_by", value: "updated_at"),
            URLQueryItem(name: "sort", value: "desc"),
            URLQueryItem(name: "per_page", value: String(perPage)),
          ],
          now: now)
        let parsed = try GitLabParser.mergeRequests(
          from: json, role: .reviewRequested, baseURL: baseURL)
        reviewRequests = Array(parsed.map(\.pullRequest).prefix(pageLimit))
      }
    } else {
      var seenAuthored: Set<String> = []
      var seenReviews: Set<String> = []
      for projectPath in projectPaths {
        try Task.checkCancellation()
        guard
          let encodedProject = projectPath.addingPercentEncoding(
            withAllowedCharacters: Self.projectPathAllowed)
        else { continue }
        let path = "/api/v4/projects/\(encodedProject)/merge_requests"
        // The user filter has to happen on the server. Asking each project for its twenty most
        // recently updated merge requests and filtering them here hid the user's own MRs and review
        // requests as soon as a project had twenty busier ones, so the tab read as empty with no CI
        // activity. Authored and review-requested are two queries: combining them would be an AND.
        if options.includeAuthored {
          let json = try await get(
            baseURL: baseURL,
            percentEncodedPath: path,
            query: [
              URLQueryItem(name: "state", value: "opened"),
              URLQueryItem(name: "scope", value: "all"),
              URLQueryItem(name: "author_id", value: String(user.id)),
              URLQueryItem(name: "order_by", value: "updated_at"),
              URLQueryItem(name: "sort", value: "desc"),
              URLQueryItem(name: "per_page", value: String(perPage)),
            ],
            now: now)
          let parsed = try GitLabParser.mergeRequests(
            from: json, role: .authored, baseURL: baseURL, fallbackProjectPath: projectPath)
          for item in parsed where isAuthored(item, by: user) {
            if seenAuthored.insert(item.pullRequest.id).inserted {
              authored.append(item.pullRequest)
            }
          }
        }
        if options.includeReviewRequests {
          let json = try await get(
            baseURL: baseURL,
            percentEncodedPath: path,
            query: [
              URLQueryItem(name: "state", value: "opened"),
              URLQueryItem(name: "scope", value: "all"),
              URLQueryItem(name: "reviewer_id", value: String(user.id)),
              URLQueryItem(name: "order_by", value: "updated_at"),
              URLQueryItem(name: "sort", value: "desc"),
              URLQueryItem(name: "per_page", value: String(perPage)),
            ],
            now: now)
          let parsed = try GitLabParser.mergeRequests(
            from: json, role: .reviewRequested, baseURL: baseURL, fallbackProjectPath: projectPath)
          for item in parsed where isReviewRequested(item, for: user) {
            var review = item.pullRequest
            review.role = .reviewRequested
            if seenReviews.insert(review.id).inserted {
              reviewRequests.append(review)
            }
          }
        }
      }
      authored = Array(authored.sorted(by: Self.mostRecentFirst).prefix(pageLimit))
      reviewRequests = Array(reviewRequests.sorted(by: Self.mostRecentFirst).prefix(pageLimit))
    }

    return PullRequestSnapshot(
      authored: authored,
      reviewRequests: reviewRequests,
      fetchedAt: now,
      rateLimit: rateLimit)
  }

  private var pageLimit: Int { max(0, options.maximumPullRequests) }
  private var perPage: Int { min(max(pageLimit, 1), 100) }

  private func fetchCurrentUser(baseURL: URL, now: Date) async throws -> GitLabParser.CurrentUser {
    if let cachedUser { return cachedUser }
    let json = try await get(
      baseURL: baseURL,
      percentEncodedPath: "/api/v4/user",
      query: [],
      now: now)
    let user = try GitLabParser.currentUser(from: json)
    cachedUser = user
    return user
  }

  private func isAuthored(
    _ item: GitLabParser.ParsedMergeRequest, by user: GitLabParser.CurrentUser
  ) -> Bool {
    if let authorID = item.authorID {
      return authorID == user.id
    }
    return item.pullRequest.author.lowercased() == user.username.lowercased()
  }

  private func isReviewRequested(
    _ item: GitLabParser.ParsedMergeRequest, for user: GitLabParser.CurrentUser
  ) -> Bool {
    item.reviewerIDs.contains(user.id)
      || item.reviewerUsernames.contains(user.username.lowercased())
  }

  private static func mostRecentFirst(_ lhs: PullRequest, _ rhs: PullRequest) -> Bool {
    switch (lhs.updatedAt, rhs.updatedAt) {
    case (let a?, let b?) where a != b: a > b
    case (_?, nil): true
    case (nil, _?): false
    default: lhs.id < rhs.id
    }
  }

  // MARK: - HTTP

  private func get(
    baseURL: URL,
    percentEncodedPath: String,
    query: [URLQueryItem],
    now: Date
  ) async throws -> JSONValue {
    guard
      let url = Self.buildURL(
        baseURL: baseURL, percentEncodedPath: percentEncodedPath, query: query)
    else {
      throw PRMonitorError.unreadableResponse
    }
    let (data, response) = try await exchange(url, baseURL: baseURL, now: now)
    return try parse(data, response, now: now)
  }

  private func exchange(
    _ url: URL, baseURL: URL, now: Date
  ) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    try ensureNotLimited(now: now)

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("NotchHub", forHTTPHeaderField: "User-Agent")

    let result: (Data, HTTPURLResponse)
    do {
      result = try await http.send(request)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch let error as PRMonitorError {
      throw error
    } catch {
      // Underlying errors may echo URLs or headers, so their text is dropped on purpose.
      throw PRMonitorError.network
    }

    let (data, response) = result
    guard let responseURL = response.url,
      GitLabParser.isTrustedURL(responseURL, matching: baseURL)
    else {
      throw PRMonitorError.unreadableResponse
    }
    guard response.expectedContentLength <= Int64(Self.maximumResponseBytes),
      data.count <= Self.maximumResponseBytes
    else {
      throw PRMonitorError.unreadableResponse
    }

    rememberRateLimit(response)
    return (data, response)
  }

  private func parse(_ data: Data, _ response: HTTPURLResponse, now: Date) throws -> JSONValue {
    switch response.statusCode {
    case 200..<300:
      guard let json = JSONValue(parsing: data) else {
        throw PRMonitorError.unreadableResponse
      }
      return json
    case 401:
      throw PRMonitorError.unauthorized
    case 404:
      throw PRMonitorError.notFound
    case 403:
      let isRateLimit =
        response.value(forHTTPHeaderField: "retry-after") != nil
        || response.value(forHTTPHeaderField: "ratelimit-remaining") == "0"
      guard isRateLimit else { throw PRMonitorError.forbidden }
      throw PRMonitorError.rateLimited(until: limitEnd(response, now: now))
    case 429:
      throw PRMonitorError.rateLimited(until: limitEnd(response, now: now))
    default:
      // Redact before truncating so a cut token cannot leave a readable fragment.
      let rawMessage = Self.errorMessage(from: data)
      throw PRMonitorError.server(
        status: response.statusCode,
        message: rawMessage.redacting(token).sanitizedForDisplay.truncated(to: 300))
    }
  }

  private static func errorMessage(from data: Data) -> String {
    guard let json = JSONValue(parsing: data) else { return "" }
    if let message = json["message"]?.stringValue { return message }
    if let description = json["error_description"]?.stringValue { return description }
    if let error = json["error"]?.stringValue { return error }
    return ""
  }

  private func ensureNotLimited(now: Date) throws {
    guard let rateLimit, rateLimit.remaining == 0, rateLimit.resetAt > now else { return }
    throw PRMonitorError.rateLimited(until: rateLimit.resetAt)
  }

  private func rememberRateLimit(_ response: HTTPURLResponse) {
    guard
      let remaining = integerHeader("ratelimit-remaining", in: response),
      let resetAt = resetDate(response)
    else { return }
    rateLimit = RateLimit(remaining: remaining, resetAt: resetAt)
  }

  private func limitEnd(_ response: HTTPURLResponse, now: Date) -> Date? {
    if let seconds = integerHeader("retry-after", in: response) {
      return now.addingTimeInterval(TimeInterval(max(0, seconds)))
    }
    return resetDate(response)
  }

  private func resetDate(_ response: HTTPURLResponse) -> Date? {
    guard let seconds = integerHeader("ratelimit-reset", in: response) else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(seconds))
  }

  private func integerHeader(_ name: String, in response: HTTPURLResponse) -> Int? {
    response.value(forHTTPHeaderField: name).flatMap { Int($0) }
  }

  private static func buildURL(
    baseURL: URL, percentEncodedPath: String, query: [URLQueryItem]
  ) -> URL? {
    guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.percentEncodedPath = percentEncodedPath
    components.queryItems = query.isEmpty ? nil : query
    guard let url = components.url, GitLabParser.isTrustedURL(url, matching: baseURL) else {
      return nil
    }
    return url
  }
}
