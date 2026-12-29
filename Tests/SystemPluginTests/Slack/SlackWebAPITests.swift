import Foundation
import Testing

@testable import PluginSlack

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

private func api(_ http: SlackStubHTTPClient) -> SlackWebAPI {
  SlackWebAPI(http: http, now: { fixedNow })
}

private let authBody = #"{"ok":true,"user_id":"U1","user":"me","team":"Acme"}"#

struct SlackWebAPITests {
  // MARK: Request shape and pinning

  @Test func everyMethodGoesToSlackOverHTTPSAndNowhereElse() async throws {
    let http = SlackStubHTTPClient { request in
      let url = try #require(request.url)
      let body =
        url.lastPathComponent == "auth.test"
        ? authBody
        : url.lastPathComponent == "users.info"
          ? #"{"ok":true,"user":{"name":"al"}}"# : #"{"ok":true}"#
      return .init(body: body)
    }
    let service = api(http)
    _ = try await service.authenticate(token: slackToken)
    _ = try await service.mentions(token: slackToken, userID: "U1")
    _ = try await service.displayName(token: slackToken, userID: "U2")
    try await service.setStatus(token: slackToken, status: .cleared)
    try await service.setPresence(token: slackToken, presence: .away)

    let requests = await http.requests
    #expect(requests.count == 6, "auth, two searches, one lookup, status, presence")
    for request in requests {
      let url = try #require(request.url)
      #expect(url.scheme == "https")
      #expect(url.host == "slack.com")
      #expect(url.path.hasPrefix("/api/"))
      #expect(url.query == nil)
      #expect(url.port == nil)
      #expect(request.httpMethod == "POST")
    }
    #expect(
      requests.compactMap { $0.url?.lastPathComponent }
        == [
          "auth.test", "search.messages", "search.messages", "users.info", "users.profile.set",
          "users.setPresence",
        ])
  }

  @Test func theTokenTravelsOnlyInTheAuthorizationHeader() async throws {
    let http = SlackStubHTTPClient(body: #"{"ok":true}"#)
    let service = api(http)
    try await service.setPresence(token: slackToken, presence: .auto)
    _ = try? await service.mentions(token: slackToken, userID: "U1")

    for request in await http.requests {
      #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(slackToken)")
      let address = request.url?.absoluteString ?? ""
      #expect(!address.contains("xoxp"))
      #expect(!slackBody(request).contains("xoxp"))
      #expect(!slackBody(request).contains("token="))
      #expect(
        request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix(
          "application/x-www-form-urlencoded") == true)
      #expect(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
      #expect(request.httpShouldHandleCookies == false)
    }
  }

  @Test func theAllowedAddressIsExactlyHTTPSSlackDotComApi() throws {
    func allowed(_ text: String) -> Bool { URL(string: text).map(SlackWebAPI.isAllowed) ?? false }
    #expect(allowed("https://slack.com/api/auth.test"))
    #expect(allowed("https://SLACK.com/api/auth.test"))
    #expect(!allowed("http://slack.com/api/auth.test"))
    #expect(!allowed("https://www.slack.com/api/auth.test"))
    #expect(!allowed("https://acme.slack.com/api/auth.test"))
    #expect(!allowed("https://slack.com.evil.example/api/auth.test"))
    #expect(!allowed("https://evil.example/slack.com/api/auth.test"))
    #expect(!allowed("https://slack.com@evil.example/api/auth.test"))
    #expect(!allowed("https://user:pw@slack.com/api/auth.test"))
    #expect(!allowed("https://slack.com:444/api/auth.test"))
    #expect(!allowed("https://slack.com/apix/auth.test"))
    #expect(!allowed("https://slack.com/"))
    #expect(!allowed("ftp://slack.com/api/auth.test"))
    for method in [
      SlackWebAPI.Method.authTest, .searchMessages, .usersInfo, .usersProfileSet, .usersSetPresence,
    ] {
      #expect(SlackWebAPI.url(for: method) != nil)
    }
  }

  @Test func anAnswerFromAnotherHostIsRefused() async throws {
    let http = SlackStubHTTPClient { _ in
      .init(body: authBody, from: URL(string: "https://evil.example/api/auth.test"))
    }
    await #expect(throws: SlackError.blockedRequest) {
      try await api(http).authenticate(token: slackToken)
    }
  }

  @Test func aRedirectIsNotFollowedAndIsAFailure() async throws {
    let http = SlackStubHTTPClient(
      body: "", status: 302, headers: ["Location": "https://evil.example/steal"])
    await #expect(throws: SlackError.server(status: 302)) {
      try await api(http).authenticate(token: slackToken)
    }
    #expect(await http.requests.count == 1)
  }

  @Test func formBodiesEncodeEverythingThatIsNotUnreserved() {
    let body = String(
      decoding: SlackWebAPI.formBody([("query", "<@U1> a&b=c"), ("n", "ü +")]), as: UTF8.self)
    #expect(body == "query=%3C%40U1%3E%20a%26b%3Dc&n=%C3%BC%20%2B")
  }

  // MARK: Calls

  @Test func mentionsRunTwoSmallSearchesAndMergeThem() async throws {
    let first = """
      {"ok":true,"messages":{"matches":[
        {"user":"U2","ts":"1700000100.0001","text":"a","channel":{"id":"C1","name":"g"}},
        {"user":"U2","ts":"1700000300.0001","text":"shared","channel":{"id":"C1","name":"g"}}]}}
      """
    let second = """
      {"ok":true,"messages":{"matches":[
        {"user":"U3","ts":"1700000300.0001","text":"shared","channel":{"id":"C1","name":"g"}},
        {"user":"U3","ts":"1700000200.0001","text":"dm","channel":{"id":"D1","is_im":true}}]}}
      """
    let http = SlackStubHTTPClient { request in
      .init(body: slackField("query", in: request) == "to:me" ? second : first)
    }
    let mentions = try await api(http).mentions(token: slackToken, userID: "U1")
    #expect(
      mentions.map(\.timestamp) == [1_700_000_300.0001, 1_700_000_200.0001, 1_700_000_100.0001])

    let requests = await http.requests
    #expect(requests.compactMap { slackField("query", in: $0) } == ["<@U1>", "to:me"])
    for request in requests {
      #expect(slackField("count", in: request) == "20")
      #expect(slackField("sort", in: request) == "timestamp")
      #expect(slackField("sort_dir", in: request) == "desc")
    }
  }

  @Test func aUserIDThatIsNotAnIDNeverReachesTheQuery() async throws {
    let http = SlackStubHTTPClient(body: #"{"ok":true}"#)
    await #expect(throws: SlackError.unreadableResponse) {
      try await api(http).mentions(token: slackToken, userID: "U1 OR from:*")
    }
    await #expect(throws: SlackError.unreadableResponse) {
      try await api(http).displayName(token: slackToken, userID: "x&y")
    }
    #expect(await http.requests.isEmpty)
  }

  @Test func theStatusIsSentAsOneJSONProfile() async throws {
    let http = SlackStubHTTPClient(body: #"{"ok":true}"#)
    let status = try #require(
      SlackStatus(
        text: "In a \"meeting\"", emoji: ":calendar:",
        expiresAt: Date(timeIntervalSince1970: 1_800_003_600)))
    try await api(http).setStatus(token: slackToken, status: status)

    let request = try #require(await http.requests.first)
    let profile = try #require(slackField("profile", in: request))
    #expect(
      profile
        == #"{"status_emoji":":calendar:","status_expiration":1800003600,"status_text":"In a \"meeting\""}"#
    )
    try await api(http).setStatus(token: slackToken, status: .cleared)
    let cleared = try #require(await http.requests.last)
    #expect(
      slackField("profile", in: cleared)
        == #"{"status_emoji":"","status_expiration":0,"status_text":""}"#)
  }

  @Test func presenceIsAwayOrAuto() async throws {
    let http = SlackStubHTTPClient(body: #"{"ok":true}"#)
    try await api(http).setPresence(token: slackToken, presence: .away)
    try await api(http).setPresence(token: slackToken, presence: .auto)
    let values = await http.requests.compactMap { slackField("presence", in: $0) }
    #expect(values == ["away", "auto"])
  }

  // MARK: Failures

  @Test func slackErrorsOnAnOKStatusBecomeTypedErrors() async throws {
    let cases: [(String, SlackError)] = [
      ("invalid_auth", .unauthorized), ("missing_scope", .missingScope),
      ("not_allowed_token_type", .forbidden), ("internal_error", .api(code: "internal_error")),
    ]
    for (code, expected) in cases {
      let http = SlackStubHTTPClient(body: #"{"ok":false,"error":""# + code + #""}"#)
      await #expect(throws: expected) { try await api(http).authenticate(token: slackToken) }
    }
  }

  @Test func rateLimitHonoursRetryAfter() async throws {
    let http = SlackStubHTTPClient(body: "{}", status: 429, headers: ["Retry-After": "42"])
    await #expect(throws: SlackError.rateLimited(until: fixedNow.addingTimeInterval(42))) {
      try await api(http).mentions(token: slackToken, userID: "U1")
    }
    #expect(await http.requests.count == 1, "the second search is not tried")
  }

  @Test func rateLimitWithoutAHeaderWaitsAMinute() async throws {
    let http = SlackStubHTTPClient(body: "{}", status: 429)
    await #expect(throws: SlackError.rateLimited(until: fixedNow.addingTimeInterval(60))) {
      try await api(http).authenticate(token: slackToken)
    }
    let ok = SlackStubHTTPClient(
      body: #"{"ok":false,"error":"ratelimited"}"#, headers: ["Retry-After": "7"])
    await #expect(throws: SlackError.rateLimited(until: fixedNow.addingTimeInterval(7))) {
      try await api(ok).authenticate(token: slackToken)
    }
    let junk = SlackStubHTTPClient(body: "{}", status: 429, headers: ["Retry-After": "soon"])
    await #expect(throws: SlackError.rateLimited(until: fixedNow.addingTimeInterval(60))) {
      try await api(junk).authenticate(token: slackToken)
    }
  }

  @Test func otherStatusesAreTypedToo() async throws {
    await #expect(throws: SlackError.unauthorized) {
      try await api(SlackStubHTTPClient(body: "", status: 401)).authenticate(token: slackToken)
    }
    await #expect(throws: SlackError.server(status: 503)) {
      try await api(SlackStubHTTPClient(body: "oops", status: 503)).authenticate(token: slackToken)
    }
    await #expect(throws: SlackError.unreadableResponse) {
      try await api(SlackStubHTTPClient(body: "<html>")).authenticate(token: slackToken)
    }
  }

  @Test func aTransportErrorNeverCarriesItsTextForward() async throws {
    let http = SlackStubHTTPClient { _ in
      throw SlackLeakyError(
        description: "POST https://slack.com/api/x with Bearer \(slackToken) failed")
    }
    do {
      _ = try await api(http).authenticate(token: slackToken)
      Issue.record("expected a failure")
    } catch {
      #expect(error as? SlackError == .network)
      #expect(!"\(error)".contains("xoxp"))
      #expect(!(error as? SlackError)!.description.contains("xoxp"))
    }
  }

  @Test func cancellationStaysCancellation() async throws {
    let cancelled = SlackStubHTTPClient { _ in throw URLError(.cancelled) }
    await #expect(throws: CancellationError.self) {
      try await api(cancelled).authenticate(token: slackToken)
    }
  }

  @Test func anOversizedAnswerIsRefused() async throws {
    let big = String(repeating: "a", count: SlackWebAPI.maximumResponseBytes + 1)
    let http = SlackStubHTTPClient(body: big)
    await #expect(throws: SlackError.responseTooLarge) {
      try await api(http).authenticate(token: slackToken)
    }
  }

  @Test func noErrorTextContainsTheToken() {
    let errors: [SlackError] = [
      .missingToken, .keychain, .unauthorized, .missingScope, .forbidden,
      .rateLimited(until: nil), .api(code: "x"), .server(status: 500), .network,
      .unreadableResponse, .responseTooLarge, .blockedRequest,
    ]
    for error in errors {
      #expect(!error.description.contains("xoxp"))
    }
  }
}
