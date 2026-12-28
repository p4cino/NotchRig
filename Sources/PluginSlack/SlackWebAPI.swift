import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Sends HTTP requests. Replaceable in tests, so no test reaches Slack.
protocol SlackHTTPClient: Sendable {
  /// Throws `SlackError.responseTooLarge` when the body is longer than `maxBytes`, without
  /// buffering more than that. Never follows a redirect.
  func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse)
}

/// What the model needs from Slack. The real implementation is `SlackWebAPI`; tests use a fake.
/// Every method takes the token as an argument, so no implementation has to keep one.
protocol SlackService: Sendable {
  func authenticate(token: String) async throws -> SlackIdentity
  /// Mentions of `userID` and direct messages to the user, newest first, at most
  /// `SlackResponseParser.maximumMatches`.
  func mentions(token: String, userID: String) async throws -> [SlackMention]
  func displayName(token: String, userID: String) async throws -> String
  func setStatus(token: String, status: SlackStatus) async throws
  func setPresence(token: String, presence: SlackPresence) async throws
}

/// The Slack Web API over HTTPS, and nothing else.
///
/// The only address ever contacted is `https://slack.com/api/<method>`, where `<method>` comes
/// from a closed list. The token travels in the `Authorization` header of a POST, never in a URL.
struct SlackWebAPI: SlackService {
  /// The methods this plugin calls, and the scope each one needs.
  enum Method: String, Sendable {
    /// No scope.
    case authTest = "auth.test"
    /// `search:read`
    case searchMessages = "search.messages"
    /// `users:read`
    case usersInfo = "users.info"
    /// `users.profile:write`
    case usersProfileSet = "users.profile.set"
    /// `users:write`
    case usersSetPresence = "users.setPresence"
  }

  /// The only host this type talks to.
  static let host = "slack.com"
  /// Answers are small. Anything larger is not what Slack documents.
  static let maximumResponseBytes = 1_048_576
  /// A rate limit without `Retry-After` is asked again after this many seconds.
  static let defaultRetryAfter: TimeInterval = 60

  let http: any SlackHTTPClient
  let now: @Sendable () -> Date

  init(http: any SlackHTTPClient, now: @escaping @Sendable () -> Date = { Date() }) {
    self.http = http
    self.now = now
  }

  // MARK: SlackService

  func authenticate(token: String) async throws -> SlackIdentity {
    try SlackResponseParser.identity(from: try await call(.authTest, token: token, form: []))
  }

  func mentions(token: String, userID: String) async throws -> [SlackMention] {
    guard let userID = SlackResponseParser.identifier(userID) else {
      throw SlackError.unreadableResponse
    }
    var lists: [[SlackMention]] = []
    for query in Self.searchQueries(userID: userID) {
      let data = try await call(
        .searchMessages, token: token,
        form: [
          ("query", query),
          ("count", String(SlackResponseParser.maximumMatches)),
          ("sort", "timestamp"), ("sort_dir", "desc"),
        ])
      lists.append(try SlackResponseParser.mentions(from: data))
    }
    return Array(SlackResponseParser.merged(lists).prefix(SlackResponseParser.maximumMatches))
  }

  func displayName(token: String, userID: String) async throws -> String {
    guard let userID = SlackResponseParser.identifier(userID) else {
      throw SlackError.unreadableResponse
    }
    let data = try await call(.usersInfo, token: token, form: [("user", userID)])
    return try SlackResponseParser.displayName(from: data)
  }

  func setStatus(token: String, status: SlackStatus) async throws {
    let profile: [String: Any] = [
      "status_text": status.text,
      "status_emoji": status.emoji,
      "status_expiration": status.expiresAt.map(Self.unixSeconds) ?? 0,
    ]
    guard
      let json = try? JSONSerialization.data(withJSONObject: profile, options: [.sortedKeys]),
      let text = String(data: json, encoding: .utf8)
    else { throw SlackError.unreadableResponse }
    _ = try await call(.usersProfileSet, token: token, form: [("profile", text)])
  }

  func setPresence(token: String, presence: SlackPresence) async throws {
    _ = try await call(.usersSetPresence, token: token, form: [("presence", presence.rawValue)])
  }

  /// Whole seconds since 1970, kept inside a range where the conversion cannot trap. A status
  /// that ends in the past or beyond 2100 is not something a preset can mean.
  static func unixSeconds(_ date: Date) -> Int {
    let seconds = date.timeIntervalSince1970
    guard seconds.isFinite else { return 0 }
    return Int(min(max(seconds, 0), 4_102_444_800))
  }

  // MARK: Queries

  /// Messages that mention the user, and direct messages to them. Two small searches are lighter
  /// than reading the history of every conversation.
  static func searchQueries(userID: String) -> [String] {
    ["<@\(userID)>", "to:me"]
  }

  // MARK: Transport

  /// The URL of `method`, or `nil` when it would not be `https://slack.com/api/…`.
  static func url(for method: Method) -> URL? {
    guard let url = URL(string: "https://\(host)/api/\(method.rawValue)"), isAllowed(url) else {
      return nil
    }
    return url
  }

  /// HTTPS, Slack's own host, the Web API path, no credentials in the URL, the default port.
  static func isAllowed(_ url: URL) -> Bool {
    guard
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme == "https",
      components.host?.lowercased() == host,
      components.path.hasPrefix("/api/"),
      components.user == nil, components.password == nil, components.port == nil
    else { return false }
    return true
  }

  /// Form encoding with only unreserved characters left as they are.
  static func formBody(_ fields: [(String, String)]) -> Data {
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    func encode(_ text: String) -> String {
      text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
    return Data(fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&").utf8)
  }

  /// Posts one call and returns the body of an answer with `ok: true`.
  ///
  /// Throws `SlackError`, or `CancellationError` when the surrounding task is cancelled.
  private func call(_ method: Method, token: String, form: [(String, String)]) async throws -> Data
  {
    guard let url = Self.url(for: method) else { throw SlackError.blockedRequest }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = Self.formBody(form)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue(
      "application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("NotchHub", forHTTPHeaderField: "User-Agent")
    // No compression: the byte cap then counts what was actually sent.
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.httpShouldHandleCookies = false

    let data: Data
    let response: HTTPURLResponse
    do {
      (data, response) = try await http.send(request, maxBytes: Self.maximumResponseBytes)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch let error as SlackError {
      throw error
    } catch {
      // The underlying error may echo the URL or headers, so its text is dropped on purpose.
      throw SlackError.network
    }
    guard data.count <= Self.maximumResponseBytes else { throw SlackError.responseTooLarge }
    try Task.checkCancellation()
    // A redirect is never followed, but the answer must also come from where it was sent.
    if let answered = response.url, !Self.isAllowed(answered) { throw SlackError.blockedRequest }
    switch response.statusCode {
    case 200..<300:
      break
    case 401:
      throw SlackError.unauthorized
    case 429:
      throw SlackError.rateLimited(until: retryDate(response))
    default:
      throw SlackError.server(status: response.statusCode)
    }
    do {
      try SlackResponseParser.checkEnvelope(data)
    } catch SlackError.rateLimited(until: nil) {
      throw SlackError.rateLimited(until: retryDate(response))
    }
    return data
  }

  /// When Slack will answer again: `Retry-After` in seconds, or a minute when it did not say.
  private func retryDate(_ response: HTTPURLResponse) -> Date {
    let seconds =
      response.value(forHTTPHeaderField: "Retry-After")
      .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
      .map { TimeInterval(max($0, 0)) } ?? Self.defaultRetryAfter
    return now().addingTimeInterval(seconds)
  }
}
