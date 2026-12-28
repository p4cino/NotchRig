import DevHubCore
import Foundation

/// Turns GitLab REST API v4 responses into the module's values. Pure functions, no I/O.
enum GitLabParser {
  /// Current authenticated user returned by `GET /api/v4/user`.
  struct CurrentUser: Hashable, Sendable {
    let id: Int
    let username: String
  }

  /// Parsed merge request along with author/reviewer identifiers and branch metadata used for
  /// project-scoped classification.
  struct ParsedMergeRequest: Hashable, Sendable {
    let pullRequest: PullRequest
    let authorID: Int?
    let reviewerIDs: Set<Int>
    let reviewerUsernames: Set<String>
    let sourceBranch: String?
    let targetBranch: String?
  }

  /// Parses `GET /api/v4/user`. Throws `PRMonitorError.unreadableResponse` when malformed.
  static func currentUser(from json: JSONValue) throws -> CurrentUser {
    guard let id = json["id"]?.intValue, id > 0,
      let rawUsername = json["username"]?.stringValue
    else {
      throw PRMonitorError.unreadableResponse
    }
    let username = rawUsername.sanitizedForDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !username.isEmpty else {
      throw PRMonitorError.unreadableResponse
    }
    return CurrentUser(id: id, username: username)
  }

  /// Parses a merge request array response. Malformed items or items whose `web_url` leaves the
  /// configured HTTPS GitLab host are skipped. Throws `PRMonitorError.unreadableResponse` when the
  /// top-level value is not an array.
  static func mergeRequests(
    from json: JSONValue,
    role: PullRequestRole,
    baseURL: URL,
    fallbackProjectPath: String? = nil
  ) throws -> [ParsedMergeRequest] {
    guard let items = json.arrayValue else {
      throw PRMonitorError.unreadableResponse
    }
    return items.compactMap {
      mergeRequest(from: $0, role: role, baseURL: baseURL, fallbackProjectPath: fallbackProjectPath)
    }
  }

  /// Parses a single merge request object, returning `nil` if malformed or untrusted.
  static func mergeRequest(
    from item: JSONValue,
    role: PullRequestRole,
    baseURL: URL,
    fallbackProjectPath: String? = nil
  ) -> ParsedMergeRequest? {
    guard let iid = item["iid"]?.intValue, iid > 0,
      let rawTitle = item["title"]?.stringValue,
      let webURL = trustedURL(item["web_url"]?.stringValue, matching: baseURL),
      let rawUsername = item["author"]?["username"]?.stringValue,
      let ref = projectRef(
        item: item,
        iid: iid,
        webURL: webURL,
        fallbackProjectPath: fallbackProjectPath)
    else { return nil }

    let title = rawTitle.sanitizedForDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
    let author = rawUsername.sanitizedForDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !author.isEmpty else { return nil }

    let isDraft = item["draft"]?.boolValue ?? item["work_in_progress"]?.boolValue ?? false
    let hasConflicts =
      item["has_conflicts"]?.boolValue == true
      || item["detailed_merge_status"]?.stringValue == "conflict"
      || item["merge_status"]?.stringValue == "cannot_be_merged"
    let ci = ciState(from: item)
    let updatedAt = GitHubParser.date(from: item["updated_at"]?.stringValue)

    var reviewerIDs: Set<Int> = []
    var reviewerUsernames: Set<String> = []
    for reviewer in item["reviewers"]?.arrayValue ?? [] {
      if let id = reviewer["id"]?.intValue, id > 0 {
        reviewerIDs.insert(id)
      }
      if let username = reviewer["username"]?.stringValue.map({ $0.lowercased() }),
        !username.isEmpty
      {
        reviewerUsernames.insert(username)
      }
    }

    let sourceBranch = item["source_branch"]?.stringValue.map {
      $0.sanitizedForDisplay.truncated(to: 120)
    }
    let targetBranch = item["target_branch"]?.stringValue.map {
      $0.sanitizedForDisplay.truncated(to: 120)
    }
    let authorID = item["author"]?["id"]?.intValue.flatMap { $0 > 0 ? $0 : nil }

    let pullRequest = PullRequest(
      ref: ref,
      title: title.isEmpty ? "(no title)" : title.truncated(to: 200),
      author: author.truncated(to: 64),
      url: webURL,
      isDraft: isDraft,
      role: role,
      ci: ci,
      hasConflicts: hasConflicts,
      updatedAt: updatedAt
    )
    return ParsedMergeRequest(
      pullRequest: pullRequest,
      authorID: authorID,
      reviewerIDs: reviewerIDs,
      reviewerUsernames: reviewerUsernames,
      sourceBranch: sourceBranch,
      targetBranch: targetBranch
    )
  }

  /// Maps GitLab `head_pipeline.status` (or fallback `pipeline.status`) to `CIState`.
  static func ciState(from item: JSONValue) -> CIState {
    let status =
      item["head_pipeline"]?["status"]?.stringValue
      ?? item["pipeline"]?["status"]?.stringValue
    return ciState(pipelineStatus: status)
  }

  static func ciState(pipelineStatus: String?) -> CIState {
    switch pipelineStatus?.lowercased() {
    case "success":
      .passing
    case "failed", "canceled", "cancelled":
      .failing
    case "running", "pending", "created", "waiting_for_resource", "preparing", "scheduled":
      .pending
    default:
      .none
    }
  }

  /// Accepts only HTTPS URLs matching the configured GitLab host and effective port, with no
  /// embedded credentials, backslashes, or control characters.
  static func trustedURL(_ text: String?, matching baseURL: URL) -> URL? {
    guard let text,
      !text.isEmpty,
      text.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
      !text.contains("\\"),
      let base = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
      base.scheme?.lowercased() == "https",
      let baseHost = base.encodedHost?.lowercased(),
      let components = URLComponents(string: text),
      components.scheme?.lowercased() == "https",
      components.encodedHost?.lowercased() == baseHost,
      (components.port ?? 443) == (base.port ?? 443),
      components.user == nil,
      components.password == nil,
      !hasAtInAuthority(text)
    else { return nil }
    return components.url
  }

  static func isTrustedURL(_ url: URL, matching baseURL: URL) -> Bool {
    trustedURL(url.absoluteString, matching: baseURL) != nil
  }

  // MARK: - Helpers

  private static func hasAtInAuthority(_ raw: String) -> Bool {
    guard raw.lowercased().hasPrefix("https://") else { return true }
    let authority = raw.dropFirst("https://".count).prefix {
      $0 != "/" && $0 != "?" && $0 != "#"
    }
    return authority.contains("@")
  }

  private static func projectRef(
    item: JSONValue,
    iid: Int,
    webURL: URL,
    fallbackProjectPath: String?
  ) -> PullRequestRef? {
    var candidates: [String] = []
    if let fullReference = item["references"]?["full"]?.stringValue,
      let bang = fullReference.firstIndex(of: "!")
    {
      candidates.append(String(fullReference[..<bang]))
    }
    if let fallbackProjectPath {
      candidates.append(fallbackProjectPath)
    }
    if let pathFromURL = projectPath(from: webURL, iid: iid) {
      candidates.append(pathFromURL)
    }
    for candidate in candidates {
      guard PRMonitorConfiguration.isValidRepository(candidate, provider: .gitlab) else {
        continue
      }
      let parts = candidate.split(separator: "/").map(String.init)
      guard parts.count >= 2, let repository = parts.last else { continue }
      let owner = parts.dropLast().joined(separator: "/")
      return PullRequestRef(owner: owner, repository: repository, number: iid)
    }
    return nil
  }

  private static func projectPath(from webURL: URL, iid: Int) -> String? {
    let path = webURL.path
    for marker in ["/-/merge_requests/\(iid)", "/merge_requests/\(iid)"] {
      if let range = path.range(of: marker) {
        let prefix = path[path.startIndex..<range.lowerBound].trimmingCharacters(
          in: CharacterSet(charactersIn: "/"))
        if !prefix.isEmpty { return prefix }
      }
    }
    return nil
  }
}
