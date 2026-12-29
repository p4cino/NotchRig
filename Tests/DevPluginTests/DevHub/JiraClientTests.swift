import DevHubCore
import DevHubTestSupport
import Foundation
import Testing

@testable import PluginJira

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

struct JiraClientTests {
  private func client(_ http: StubHTTPClient) throws -> JiraClient {
    let account = try #require(JiraAccount(site: "example.atlassian.net", email: "me@example.com"))
    return JiraClient(account: account, token: "secret", http: http)
  }

  private static func body(of request: URLRequest) -> JSONValue? {
    request.httpBody.flatMap { JSONValue(parsing: String(decoding: $0, as: UTF8.self)) }
  }

  // MARK: Search

  @Test func searchSendsJQLAndFollowsPages() async throws {
    let http = StubHTTPClient { request in
      Self.body(of: request)?["nextPageToken"] == nil
        ? .init(
          body: """
            {"issues":[{"key":"APP-1","fields":{"summary":"First","status":{"name":"To Do"},
             "issuetype":{"name":"Bug"}}},{"key":"odd key"}],"nextPageToken":"p2"}
            """)
        : .init(body: #"{"issues":[{"key":"APP-2","fields":{"summary":"Second"}}]}"#)
    }
    let tickets = try await client(http).search(jql: "assignee = currentUser()")

    #expect(tickets.map(\.key.description) == ["APP-1", "APP-2"])
    #expect(tickets.first?.status == "To Do")
    #expect(tickets.first?.type == "Bug")
    let requests = await http.requests
    #expect(requests.count == 2)
    let first = try #require(requests.first)
    #expect(first.url?.absoluteString == "https://example.atlassian.net/rest/api/3/search/jql")
    #expect(first.httpMethod == "POST")
    #expect(
      first.value(forHTTPHeaderField: "Authorization")
        == "Basic \(Data("me@example.com:secret".utf8).base64EncodedString())")
    #expect(Self.body(of: first)?["jql"] == "assignee = currentUser()")
    #expect(Self.body(of: requests[1])?["nextPageToken"] == "p2")
  }

  @Test func searchStopsWhenAPageTokenRepeats() async throws {
    let http = StubHTTPClient { _ in .init(body: #"{"issues":[],"nextPageToken":"same"}"#) }
    #expect(try await client(http).search(jql: "x").isEmpty)
    #expect(await http.requests.count == 2)
  }

  @Test func searchStopsOnOscillatingTokensAndIsLast() async throws {
    let oscillating = StubHTTPClient { request in
      let next = Self.body(of: request)?["nextPageToken"]?.stringValue == "a" ? "b" : "a"
      return .init(body: #"{"issues":[],"nextPageToken":"\#(next)"}"#)
    }
    #expect(try await client(oscillating).search(jql: "x").isEmpty)
    #expect(await oscillating.requests.count == 3)

    let last = StubHTTPClient { _ in
      .init(body: #"{"issues":[],"isLast":true,"nextPageToken":"ignored"}"#)
    }
    #expect(try await client(last).search(jql: "x").isEmpty)
    #expect(await last.requests.count == 1)
  }

  @Test(arguments: [
    (401, JiraError.unauthorized), (403, .forbidden), (404, .notFound), (429, .rateLimited),
    (302, .server(status: 302, message: "")), (200, .unreadableResponse),
  ])
  func mapsFailures(status: Int, error: JiraError) async throws {
    let client = try client(StubHTTPClient { _ in .init(status: status, body: "<html>") })
    await #expect(throws: error) { try await client.search(jql: "x") }
  }

  @Test func passesOnJiraExplanation() async throws {
    let http = StubHTTPClient { _ in
      .init(status: 400, body: #"{"errorMessages":["Field 'x' does not exist."]}"#)
    }
    let client = try client(http)
    await #expect(throws: JiraError.server(status: 400, message: "Field 'x' does not exist.")) {
      try await client.search(jql: "x = 1")
    }
    let fieldError = try self.client(
      StubHTTPClient { _ in .init(status: 400, body: #"{"errors":{"jql":"Bad query"}}"#) })
    await #expect(throws: JiraError.server(status: 400, message: "Bad query")) {
      try await fieldError.search(jql: "bad")
    }
  }

  @Test func sanitizesTicketDisplayFields() throws {
    let ticket = try #require(
      JiraTicket([
        "key": "APP-9",
        "fields": [
          "summary": "Fix\u{202E}\u{0000} login",
          "status": ["name": "In\u{202E} Progress"],
          "issuetype": ["name": "Bug\u{0007} Report"],
        ],
      ]))
    #expect(ticket.summary == "Fix login")
    #expect(ticket.status == "In Progress")
    #expect(ticket.type == "Bug Report")
  }

  // MARK: Details

  @Test func loadsTicketWithCriteriaFieldAndComments() async throws {
    let http = StubHTTPClient { request in
      request.url?.path().hasSuffix("/comment") == true
        ? .init(
          body: """
            {"comments":[
              {"author":{"displayName":"Ola"},"body":{"type":"doc","content":[
                {"type":"paragraph","content":[{"type":"text","text":"Newest"}]}]}},
              {"author":{"displayName":"Jan"},"body":"Oldest"},
              {"author":{"displayName":"Bot"},"body":{"type":"doc","content":[]}}]}
            """)
        : .init(
          body: """
            {"names":{"customfield_1":"Acceptance Criteria","summary":"Summary"},
             "fields":{"summary":"Login","description":{"type":"doc","content":[
              {"type":"paragraph","content":[{"type":"text","text":"Details"}]}]},
              "customfield_1":"It works"}}
            """)
    }
    let item = try await client(http).workItem(for: try issueKey("APP-1"))
    #expect(item.summary == "Login")
    #expect(item.details == "Details")
    #expect(item.acceptanceCriteria == "It works")
    #expect(item.comments.map(\.author) == ["Jan", "Ola"])
    #expect(item.comments.map(\.text) == ["Oldest", "Newest"])
  }

  @Test func findsCriteriaInTheDescription() {
    let markdown =
      "Intro\n\n## Acceptance Criteria:\n\n- One\n\n### Detail\n\n- Two\n\n## Notes\n\nNo"
    #expect(
      JiraIssueParser.criteriaSection(of: markdown) == "- One\n\n### Detail\n\n- Two")
    #expect(JiraIssueParser.criteriaSection(of: "**Acceptance criteria**\n- One") == "- One")
    #expect(JiraIssueParser.criteriaSection(of: "The acceptance criteria are vague.") == nil)
  }

  @Test func transitionMatchesTargetStatus() async throws {
    let http = StubHTTPClient { request in
      request.httpMethod == "GET"
        ? .init(
          body: """
            {"transitions":[{"id":"1","name":"Close","to":{"name":"Done"}},
             {"id":"2","name":"Start","to":{"name":"In Progress"}}]}
            """)
        : .init(status: 204, body: "")
    }
    let client = try client(http)
    try await client.transition(try issueKey("APP-1"), to: "in progress")
    let sent = await http.requests.last.flatMap(Self.body)
    #expect(sent == ["transition": ["id": "2"]])
    await #expect(throws: JiraError.unknownTransition("Nope")) {
      try await client.transition(try issueKey("APP-1"), to: "Nope")
    }
  }

  // MARK: Configuration

  @Test func accountAcceptsHostNamesOnly() throws {
    let account = try #require(
      JiraAccount(site: " https://Example.atlassian.net/jira/x ", email: "me@example.com"))
    #expect(account.host == "example.atlassian.net")
    #expect(
      account.keychainItem
        == KeychainItem(
          service: "dev.notchhub.jira", account: "me@example.com@example.atlassian.net"))
    for site in ["", "localhost", "http://a.b", "a.b:80", "user@evil.com", "a..b", "-a.b", "a.b?x"]
    {
      #expect(JiraAccount(site: site, email: "me@example.com") == nil)
    }
    for email in ["", "me", "me:x@example.com", "me @example.com"] {
      #expect(JiraAccount(site: "a.b", email: email) == nil)
    }
  }

  @Test func configurationIsTolerantAndSafeByDefault() throws {
    let json = #"{"site":"a.b","mode":"unknown","jql":"  "}"#
    let configuration = try JSONDecoder().decode(JiraConfiguration.self, from: Data(json.utf8))
    #expect(configuration.site == "a.b")
    #expect(configuration.mode == .propose)
    #expect(!configuration.transitionsOnRun)
    #expect(configuration.effectiveJQL == JiraConfiguration.defaultJQL)
    #expect(JiraConfiguration.defaultJQL.contains("assignee = currentUser()"))
  }
}
