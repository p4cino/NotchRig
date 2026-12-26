import DevHubCore
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// GitHub REST API v3 with conditional requests (`ETag`) and rate-limit awareness.
actor GitHubProvider: PullRequestProvider {
  private static let host = "api.github.com"
  private static let apiVersion = "2022-11-28"
  /// Bounds memory for a long-running app. One poll touches only a few dozen URLs.
  private static let cacheLimit = 200

  private struct CacheEntry {
    let etag: String
    let body: JSONValue
  }

  private let token: String
  private let http: any PRHTTPClient
  private let options: PRFetchOptions
  private var cache: [String: CacheEntry] = [:]
  /// Cache keys, least recently used first.
  private var recency: [String] = []
  private var rateLimit: RateLimit?

  init(token: String, http: any PRHTTPClient, options: PRFetchOptions) {
    self.token = token
    self.http = http
    self.options = options
  }

  func fetchSnapshot(now: Date) async throws -> PullRequestSnapshot {
    var authored: [PullRequest] = []
    var reviewRequests: [PullRequest] = []
    if options.includeAuthored {
      let hits = try await search("is:pr is:open archived:false author:@me", now: now)
      // Sequential on purpose: parallel requests would spend the rate limit in one burst.
      for hit in hits.prefix(pageLimit) {
        try Task.checkCancellation()
        authored.append(try await authoredPullRequest(from: hit, now: now))
      }
    }
    if options.includeReviewRequests {
      let hits = try await search(
        "is:pr is:open archived:false draft:false review-requested:@me", now: now)
      reviewRequests = hits.prefix(pageLimit).map { hit in
        PullRequest(
          ref: hit.ref, title: hit.title, author: hit.author, url: hit.url,
          isDraft: hit.isDraft, role: .reviewRequested, ci: .none, hasConflicts: false,
          updatedAt: hit.updatedAt)
      }
    }
    return PullRequestSnapshot(
      authored: authored, reviewRequests: reviewRequests, fetchedAt: now, rateLimit: rateLimit)
  }

  private var pageLimit: Int { max(0, options.maximumPullRequests) }

  private func search(_ qualifiers: String, now: Date) async throws -> [GitHubParser.SearchHit] {
    let repositories = options.repositories
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .map { "repo:\($0)" }
    let query = ([qualifiers] + repositories).joined(separator: " ")
    let json = try await get(
      "/search/issues",
      query: [
        URLQueryItem(name: "q", value: query),
        URLQueryItem(name: "sort", value: "updated"),
        URLQueryItem(name: "order", value: "desc"),
        URLQueryItem(name: "per_page", value: String(pageLimit)),
      ],
      now: now)
    return try GitHubParser.searchHits(from: json)
  }

  private func authoredPullRequest(
    from hit: GitHubParser.SearchHit, now: Date
  ) async throws -> PullRequest {
    let repository = "/repos/\(hit.ref.owner)/\(hit.ref.repository)"
    // A pull request that closed after the search, or that the token may not read, is shown
    // without CI instead of failing the whole poll.
    guard
      let pull = try await optionalGet("\(repository)/pulls/\(hit.ref.number)", now: now)
    else {
      return PullRequest(
        ref: hit.ref, title: hit.title, author: hit.author, url: hit.url,
        isDraft: hit.isDraft, role: .authored, ci: .none, hasConflicts: false,
        updatedAt: hit.updatedAt)
    }
    let details = try GitHubParser.details(from: pull)
    // The SHA becomes a path segment, so only hex digits are accepted.
    guard !details.headSHA.isEmpty, details.headSHA.allSatisfy({ $0.isHexDigit }) else {
      throw PRMonitorError.unreadableResponse
    }
    let commit = "\(repository)/commits/\(details.headSHA)"
    // A token without the checks permission gets 403. Show the PR without CI rather than
    // failing the whole poll.
    let checkRuns = try await optionalGet(
      "\(commit)/check-runs",
      query: [URLQueryItem(name: "per_page", value: "100")], now: now)
    let status = try await optionalGet("\(commit)/status", now: now)
    return PullRequest(
      ref: hit.ref, title: hit.title, author: hit.author, url: hit.url,
      isDraft: hit.isDraft || details.isDraft, role: .authored,
      ci: GitHubParser.ciState(checkRuns: checkRuns, combinedStatus: status),
      hasConflicts: details.hasConflicts, updatedAt: hit.updatedAt)
  }

  /// `nil` when the token cannot read this input. Any other failure still aborts the poll.
  private func optionalGet(
    _ path: String, query: [URLQueryItem] = [], now: Date
  ) async throws -> JSONValue? {
    do {
      return try await get(path, query: query, now: now)
    } catch PRMonitorError.notFound, PRMonitorError.forbidden {
      return nil
    }
  }

  /// Returns the JSON body of a GET, reusing the cached body when GitHub answers 304.
  private func get(
    _ path: String, query: [URLQueryItem] = [], now: Date
  ) async throws -> JSONValue {
    guard let url = Self.url(path: path, query: query) else {
      throw PRMonitorError.unreadableResponse
    }
    let key = url.absoluteString
    var (data, response) = try await exchange(url, sendingETag: true, now: now)
    if response.statusCode == 304 {
      if let cached = cache[key] {
        touch(key)
        return cached.body
      }
      // Not expected, because an ETag is only sent for cached URLs. Retry once unconditionally.
      (data, response) = try await exchange(url, sendingETag: false, now: now)
      guard response.statusCode != 304 else { throw PRMonitorError.unreadableResponse }
    }
    return try parse(data, response, key: key, now: now)
  }

  private func exchange(
    _ url: URL, sendingETag: Bool, now: Date
  ) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    try ensureNotLimited(now: now)
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue(Self.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
    request.setValue("NotchHub", forHTTPHeaderField: "User-Agent")
    if sendingETag, let etag = cache[url.absoluteString]?.etag {
      request.setValue(etag, forHTTPHeaderField: "If-None-Match")
    }
    let result: (Data, HTTPURLResponse)
    do {
      result = try await http.send(request)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch {
      // The underlying error may echo the URL or headers, so its text is dropped on purpose.
      throw PRMonitorError.network
    }
    rememberRateLimit(result.1)
    return result
  }

  private func parse(
    _ data: Data, _ response: HTTPURLResponse, key: String, now: Date
  ) throws -> JSONValue {
    switch response.statusCode {
    case 200..<300:
      guard let json = JSONValue(parsing: data) else { throw PRMonitorError.unreadableResponse }
      if let etag = response.value(forHTTPHeaderField: "ETag") {
        store(CacheEntry(etag: etag, body: json), for: key)
      } else {
        // Without a validator, an older body must never answer a later 304.
        forget(key)
      }
      return json
    case 401:
      throw PRMonitorError.unauthorized
    case 404:
      throw PRMonitorError.notFound
    case 403, 429:
      let isRateLimit =
        response.value(forHTTPHeaderField: "retry-after") != nil
        || response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
      guard isRateLimit else { throw PRMonitorError.forbidden }
      throw PRMonitorError.rateLimited(until: limitEnd(response, now: now))
    default:
      // Redact before truncating, so a cut token cannot leave a readable fragment.
      let message = JSONValue(parsing: data)?["message"]?.stringValue ?? ""
      throw PRMonitorError.server(
        status: response.statusCode,
        message: message.redacting(token).sanitizedForDisplay.truncated(to: 300))
    }
  }

  /// Refuses to send when GitHub has said the quota is spent, so a poll cannot hammer the API.
  private func ensureNotLimited(now: Date) throws {
    guard let rateLimit, rateLimit.remaining == 0, rateLimit.resetAt > now else { return }
    throw PRMonitorError.rateLimited(until: rateLimit.resetAt)
  }

  private func rememberRateLimit(_ response: HTTPURLResponse) {
    guard
      let remaining = integerHeader("x-ratelimit-remaining", in: response),
      let resetAt = resetDate(response)
    else { return }
    rateLimit = RateLimit(remaining: remaining, resetAt: resetAt)
  }

  /// When GitHub will answer again. `retry-after` counts from now and wins over the reset time.
  private func limitEnd(_ response: HTTPURLResponse, now: Date) -> Date? {
    if let seconds = integerHeader("retry-after", in: response) {
      return now.addingTimeInterval(TimeInterval(seconds))
    }
    return resetDate(response)
  }

  private func resetDate(_ response: HTTPURLResponse) -> Date? {
    guard let seconds = integerHeader("x-ratelimit-reset", in: response) else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(seconds))
  }

  private func integerHeader(_ name: String, in response: HTTPURLResponse) -> Int? {
    response.value(forHTTPHeaderField: name).flatMap { Int($0) }
  }

  private func store(_ entry: CacheEntry, for key: String) {
    cache[key] = entry
    touch(key)
    while cache.count > Self.cacheLimit, let oldest = recency.first {
      recency.removeFirst()
      cache[oldest] = nil
    }
  }

  private func touch(_ key: String) {
    recency.removeAll { $0 == key }
    recency.append(key)
  }

  private func forget(_ key: String) {
    cache[key] = nil
    recency.removeAll { $0 == key }
  }

  private static func url(path: String, query: [URLQueryItem]) -> URL? {
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.path = path
    components.queryItems = query.isEmpty ? nil : query
    return components.url
  }
}
