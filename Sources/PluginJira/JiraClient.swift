import DevHubCore
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

enum JiraError: UserFacingError, Hashable, Sendable {
  case notConfigured
  case missingToken
  case unauthorized
  case forbidden
  case notFound
  case rateLimited
  /// `message` is Jira's own explanation, for example of a JQL mistake.
  case server(status: Int, message: String)
  case unreadableResponse
  case unknownTransition(String)

  var description: String {
    switch self {
    case .notConfigured: L10n.string("Enter your Jira site and email in Settings › Plugins.")
    case .missingToken: L10n.string("Save a Jira API token in Settings › Plugins.")
    case .unauthorized: L10n.string("Jira rejected the email or API token.")
    case .forbidden: L10n.string("Your Jira account may not do this.")
    case .notFound: L10n.string("Jira could not find it, or your account may not see it.")
    case .rateLimited: L10n.string("Jira is limiting requests. Try again in a moment.")
    case .server(let status, let message):
      message.isEmpty ? L10n.format("Jira answered with status %lld.", status) : message
    case .unreadableResponse:
      L10n.string("Jira sent a response this version does not understand.")
    case .unknownTransition(let name):
      L10n.format("The ticket cannot move to “%@” from its status.", name)
    }
  }
}

/// Jira Cloud REST API v3.
struct JiraClient: Sendable {
  private static let pageSize = 50
  private static let maximumPages = 10
  static let maximumTickets = 100
  static let maximumComments = 20

  let account: JiraAccount
  private let token: String
  private let http: any HTTPClient

  init(account: JiraAccount, token: String, http: any HTTPClient) {
    self.account = account
    self.token = token
    self.http = http
  }

  /// Runs a JQL search and follows its pages, up to `maximumTickets` tickets.
  func search(jql: String) async throws -> [JiraTicket] {
    var tickets: [JiraTicket] = []
    var pageToken: String?
    var seenTokens: Set<String> = []
    var pages = 0
    repeat {
      var body: [String: JSONValue] = [
        "jql": .string(jql),
        "maxResults": .integer(Int64(Self.pageSize)),
        "fields": ["summary", "status", "issuetype", "priority"],
      ]
      body["nextPageToken"] = pageToken.map(JSONValue.string)
      let page = try await send("POST", "/rest/api/3/search/jql", body: .object(body))
      pages += 1
      guard let issues = page["issues"]?.arrayValue else { throw JiraError.unreadableResponse }
      tickets += issues.compactMap(JiraTicket.init)
      guard page["isLast"]?.boolValue != true else { break }
      let next = page["nextPageToken"]?.stringValue
      // A repeated or oscillating token would loop forever.
      pageToken = next.flatMap { seenTokens.insert($0).inserted ? $0 : nil }
    } while pageToken != nil && tickets.count < Self.maximumTickets && pages < Self.maximumPages
    return Array(tickets.prefix(Self.maximumTickets))
  }

  /// Loads the description, acceptance criteria and latest comments of one ticket.
  func workItem(for key: IssueKey) async throws -> WorkItem {
    async let issue = send(
      "GET", "/rest/api/3/issue/\(key)",
      // Acceptance criteria are a custom field whose ID differs between sites, so ask for all
      // fields together with their names.
      query: [.init(name: "fields", value: "*all"), .init(name: "expand", value: "names")])
    async let comments = send(
      "GET", "/rest/api/3/issue/\(key)/comment",
      query: [
        .init(name: "orderBy", value: "-created"),
        .init(name: "maxResults", value: String(Self.maximumComments)),
      ])
    return try await JiraIssueParser.workItem(for: key, issue: issue, comments: comments)
  }

  /// Moves the ticket to the status, or through the transition, called `name`.
  func transition(_ key: IssueKey, to name: String) async throws {
    let path = "/rest/api/3/issue/\(key)/transitions"
    let transitions = try await send("GET", path)["transitions"]?.arrayValue ?? []
    let match = transitions.first { transition in
      [transition["to"]?["name"], transition["name"]].contains {
        $0?.stringValue?.caseInsensitiveCompare(name) == .orderedSame
      }
    }
    guard let id = match?["id"]?.stringValue else { throw JiraError.unknownTransition(name) }
    _ = try await send("POST", path, body: ["transition": ["id": .string(id)]])
  }

  private func send(
    _ method: String, _ path: String, query: [URLQueryItem] = [], body: JSONValue? = nil
  ) async throws -> JSONValue {
    guard let url = account.url(path: path, query: query) else { throw JiraError.notConfigured }
    var request = URLRequest(url: url)
    request.httpMethod = method
    let credentials = Data("\(account.email):\(token)".utf8).base64EncodedString()
    request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode(body)
    }
    let (data, response) = try await http.send(request)
    let json = JSONValue(parsing: data)
    switch response.statusCode {
    case 204: return .null
    case 200..<300:
      guard let json else { throw JiraError.unreadableResponse }
      return json
    case 401: throw JiraError.unauthorized
    case 403: throw JiraError.forbidden
    case 404: throw JiraError.notFound
    case 429: throw JiraError.rateLimited
    case let status:
      let errorMessages = json?["errorMessages"]?.arrayValue?.compactMap(\.stringValue) ?? []
      let fieldErrors =
        json?["errors"]?.objectValue?
        .sorted { $0.key < $1.key }
        .compactMap { $0.value.stringValue } ?? []
      let messages = errorMessages.isEmpty ? fieldErrors : errorMessages
      throw JiraError.server(
        status: status,
        message: messages.joined(separator: " ").sanitizedForDisplay.truncated(to: 300))
    }
  }
}
