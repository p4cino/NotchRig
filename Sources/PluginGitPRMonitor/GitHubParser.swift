import DevHubCore
import Foundation

/// Turns GitHub REST responses into the module's values. Pure functions, no I/O.
enum GitHubParser {
  /// A pull request found by a search, before its checks are known.
  struct SearchHit: Hashable, Sendable {
    let ref: PullRequestRef
    let title: String
    let author: String
    let url: URL
    let isDraft: Bool
    let updatedAt: Date?
  }

  /// What `GET /repos/{owner}/{repo}/pulls/{number}` adds to a search hit.
  struct Details: Hashable, Sendable {
    let headSHA: String
    let hasConflicts: Bool
    let isDraft: Bool
  }

  /// Parses the `items` of `GET /search/issues`. Items that are malformed or point outside
  /// github.com are skipped. Throws `PRMonitorError.unreadableResponse` without `items`.
  static func searchHits(from json: JSONValue) throws -> [SearchHit] {
    guard let items = json["items"]?.arrayValue else {
      throw PRMonitorError.unreadableResponse
    }
    return items.compactMap(searchHit(from:))
  }

  /// Parses a pull request object. Throws `PRMonitorError.unreadableResponse` without a head SHA.
  static func details(from json: JSONValue) throws -> Details {
    guard let sha = json["head"]?["sha"]?.stringValue, isCommitSHA(sha) else {
      throw PRMonitorError.unreadableResponse
    }
    // GitHub reports `mergeable` as null while it is still computing, which is not a conflict.
    let hasConflicts =
      json["mergeable_state"]?.stringValue == "dirty" || json["mergeable"]?.boolValue == false
    return Details(
      headSHA: sha,
      hasConflicts: hasConflicts,
      isDraft: json["draft"]?.boolValue ?? false
    )
  }

  /// Combines the `check_runs` response and the combined commit status. `nil` means the request
  /// was not made or failed softly.
  static func ciState(checkRuns: JSONValue?, combinedStatus: JSONValue?) -> CIState {
    var outcomes: [CIState] = []
    for run in checkRuns?["check_runs"]?.arrayValue ?? [] {
      if let outcome = checkRunOutcome(run) { outcomes.append(outcome) }
    }
    // The combined `state` is deliberately not read: GitHub reports "pending" for a commit with
    // no statuses at all, which would make every such commit look busy.
    for status in combinedStatus?["statuses"]?.arrayValue ?? [] {
      if let outcome = statusOutcome(status) { outcomes.append(outcome) }
    }
    // `CIState` is ordered from least to most urgent, so the maximum is the aggregate.
    return outcomes.max() ?? .none
  }

  /// ISO 8601 with or without fractional seconds.
  static func date(from text: String?) -> Date? {
    guard let text else { return nil }
    // Formatters are not Sendable, so they are created per call instead of being kept in a static.
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: text) { return date }
    return ISO8601DateFormatter().date(from: text)
  }

  // MARK: - Search items

  private static func searchHit(from item: JSONValue) -> SearchHit? {
    // Plain issues also appear in search results; only pull requests have this key.
    guard item["pull_request"] != nil,
      let number = item["number"]?.intValue, number > 0,
      let rawTitle = item["title"]?.stringValue,
      let url = githubURL(item["html_url"]?.stringValue),
      let login = item["user"]?["login"]?.stringValue,
      let repositoryURL = item["repository_url"]?.stringValue,
      let repository = repositoryRef(repositoryURL, number: number)
    else { return nil }

    let title = rawTitle.sanitizedForDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
    return SearchHit(
      ref: repository,
      title: title.isEmpty ? "(no title)" : title.truncated(to: 200),
      author: login.sanitizedForDisplay.truncated(to: 64),
      url: url,
      isDraft: item["draft"]?.boolValue ?? false,
      updatedAt: date(from: item["updated_at"]?.stringValue)
    )
  }

  /// Accepts only `https://github.com/...` so that opening the link never leaves GitHub.
  private static func githubURL(_ text: String?) -> URL? {
    guard let text,
      let components = URLComponents(string: text),
      components.scheme == "https",
      components.host?.lowercased() == "github.com",
      components.user == nil,
      components.password == nil,
      components.port == nil
    else { return nil }
    return components.url
  }

  /// Reads owner and repository from the last two path components of `repository_url`.
  private static func repositoryRef(_ text: String, number: Int) -> PullRequestRef? {
    let parts = (URLComponents(string: text)?.path ?? "")
      .split(separator: "/")
      .map(String.init)
    guard parts.count >= 2 else { return nil }
    let owner = parts[parts.count - 2]
    let repository = parts[parts.count - 1]
    guard isPathName(owner), isPathName(repository) else { return nil }
    return PullRequestRef(owner: owner, repository: repository, number: number)
  }

  /// Owner and repository names become path segments in later API calls, so `.` and `..` are
  /// refused even though they match the character set.
  private static func isPathName(_ name: String) -> Bool {
    guard !name.isEmpty, name != ".", name != ".." else { return false }
    return name.unicodeScalars.allSatisfy { scalar in
      switch scalar {
      case "A"..."Z", "a"..."z", "0"..."9", ".", "_", "-": true
      default: false
      }
    }
  }

  // MARK: - Pull request details

  private static func isCommitSHA(_ text: String) -> Bool {
    (1...64).contains(text.count)
      && text.unicodeScalars.allSatisfy { scalar in
        switch scalar {
        case "0"..."9", "a"..."f", "A"..."F": true
        default: false
        }
      }
  }

  // MARK: - Checks

  /// Returns `nil` for runs whose result is not known yet or not one the user acts on.
  private static func checkRunOutcome(_ run: JSONValue) -> CIState? {
    // A run that has not completed (or reports no status) is still pending.
    guard run["status"]?.stringValue == "completed" else { return .pending }
    switch run["conclusion"]?.stringValue {
    case "failure", "timed_out", "cancelled", "action_required", "startup_failure":
      return .failing
    case "success", "neutral", "skipped":
      return .passing
    default:
      // Covers `stale`, unknown values, and a completed run without a conclusion.
      return nil
    }
  }

  private static func statusOutcome(_ status: JSONValue) -> CIState? {
    switch status["state"]?.stringValue {
    case "failure", "error": .failing
    case "pending": .pending
    case "success": .passing
    default: nil
    }
  }
}
