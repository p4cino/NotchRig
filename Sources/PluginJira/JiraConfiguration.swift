import DevHubCore
import Foundation

/// Non-secret settings. The API token is stored only in the Keychain.
struct JiraConfiguration: Hashable, Codable, Sendable {
  static let defaultJQL =
    "assignee = currentUser() AND resolution = Unresolved ORDER BY updated DESC"

  /// Host name such as `example.atlassian.net`. A pasted `https://` URL works too.
  var site = ""
  var email = ""
  var jql = Self.defaultJQL
  /// Status to move a ticket to when a run starts. Off by default.
  var transitionsOnRun = false
  var transitionName = "In Progress"
  var mode = WorkflowMode.propose
  /// The runner used last, or `nil` for the first available one.
  var runnerID: String?

  init() {}

  /// Tolerates missing and unknown values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    site = read(.site, or: defaults.site)
    email = read(.email, or: defaults.email)
    jql = read(.jql, or: defaults.jql)
    transitionsOnRun = read(.transitionsOnRun, or: defaults.transitionsOnRun)
    transitionName = read(.transitionName, or: defaults.transitionName)
    mode = read(.mode, or: defaults.mode)
    runnerID = try? container.decodeIfPresent(String.self, forKey: .runnerID)
  }

  var account: JiraAccount? { JiraAccount(site: site, email: email) }

  var effectiveJQL: String {
    let trimmed = jql.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? Self.defaultJQL : trimmed
  }
}

/// A validated Jira Cloud site and user. The connection always uses HTTPS.
struct JiraAccount: Hashable, Sendable {
  let host: String
  let email: String

  init?(site: String, email: String) {
    var site = site.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if site.hasPrefix("https://") {
      site.removeFirst("https://".count)
    }
    let host = String(site.prefix { $0 != "/" })
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    let isHostName =
      labels.count >= 2
      && labels.allSatisfy { label in
        !label.isEmpty && !label.hasPrefix("-") && !label.hasSuffix("-")
          && label.utf8.allSatisfy {
            (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D
          }
      }
    let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      isHostName, email.contains("@"),
      // A colon would end the user name in HTTP Basic authentication.
      !email.contains(where: { $0.isWhitespace || $0 == ":" })
    else { return nil }
    self.host = host
    self.email = email
  }

  /// Each site and user pair has its own item, so switching accounts never mixes up tokens.
  var keychainItem: KeychainItem {
    KeychainItem(service: "dev.notchrig.jira", account: "\(email)@\(host)")
  }

  func url(path: String, query: [URLQueryItem] = []) -> URL? {
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.path = path
    components.queryItems = query.isEmpty ? nil : query
    return components.url
  }

  func browseURL(for key: IssueKey) -> URL? {
    url(path: "/browse/\(key)")
  }
}
