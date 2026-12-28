import DevHubCore
import Foundation
import Testing

@testable import PluginGitPRMonitor

struct GitLabParserTests {
  private let baseURL = URL(string: "https://gitlab.example.com")!

  private func jsonObject(_ object: Any) throws -> JSONValue {
    let data = try JSONSerialization.data(withJSONObject: object)
    return try #require(JSONValue(parsing: data))
  }

  private func mergeRequestObject(
    iid: Int? = 42,
    title: String? = "Add GitLab support",
    authorID: Int? = 7,
    authorUsername: String? = "alice",
    webURL: String? = "https://gitlab.example.com/org/team/app/-/merge_requests/42",
    fullReference: String? = "org/team/app!42",
    sourceBranch: String? = "feat/gitlab",
    targetBranch: String? = "main",
    draft: Bool? = nil,
    workInProgress: Bool? = nil,
    hasConflicts: Bool? = nil,
    detailedMergeStatus: String? = nil,
    mergeStatus: String? = nil,
    headPipelineStatus: Any? = nil,
    pipelineStatus: String? = nil,
    reviewers: [[String: Any]]? = nil,
    updatedAt: String? = "2026-12-26T18:02:24Z"
  ) -> [String: Any] {
    var item: [String: Any] = [:]
    if let iid { item["iid"] = iid }
    if let title { item["title"] = title }
    if authorID != nil || authorUsername != nil {
      var author: [String: Any] = [:]
      if let authorID { author["id"] = authorID }
      if let authorUsername { author["username"] = authorUsername }
      item["author"] = author
    }
    if let webURL { item["web_url"] = webURL }
    if let fullReference { item["references"] = ["full": fullReference] }
    if let sourceBranch { item["source_branch"] = sourceBranch }
    if let targetBranch { item["target_branch"] = targetBranch }
    if let draft { item["draft"] = draft }
    if let workInProgress { item["work_in_progress"] = workInProgress }
    if let hasConflicts { item["has_conflicts"] = hasConflicts }
    if let detailedMergeStatus { item["detailed_merge_status"] = detailedMergeStatus }
    if let mergeStatus { item["merge_status"] = mergeStatus }
    if let headPipelineStatus {
      if headPipelineStatus is NSNull {
        item["head_pipeline"] = NSNull()
      } else {
        item["head_pipeline"] = ["status": headPipelineStatus]
      }
    }
    if let pipelineStatus {
      item["pipeline"] = ["status": pipelineStatus]
    }
    if let reviewers { item["reviewers"] = reviewers }
    if let updatedAt { item["updated_at"] = updatedAt }
    return item
  }

  // MARK: Current user

  @Test func currentUserParsesIDAndSanitizedUsername() throws {
    let json = try jsonObject(["id": 99, "username": " \u{202E}alice\u{0007} "])
    let user = try GitLabParser.currentUser(from: json)
    #expect(user == GitLabParser.CurrentUser(id: 99, username: "alice"))
  }

  @Test(arguments: [
    "{}",
    #"{"id":0,"username":"alice"}"#,
    #"{"id":-1,"username":"alice"}"#,
    #"{"id":1}"#,
    #"{"id":1,"username":"   "}"#,
    "[]",
  ])
  func currentUserRejectsMalformedPayloads(_ raw: String) throws {
    let json = try #require(JSONValue(parsing: raw))
    #expect(throws: PRMonitorError.unreadableResponse) {
      try GitLabParser.currentUser(from: json)
    }
  }

  // MARK: Merge requests

  @Test func parsesEveryFieldForNestedGroupProject() throws {
    let json = try jsonObject([
      mergeRequestObject(
        draft: true,
        hasConflicts: true,
        headPipelineStatus: "success",
        reviewers: [
          ["id": 12, "username": "Bob"],
          ["id": 15, "username": "carol"],
        ]
      )
    ])
    let parsed = try GitLabParser.mergeRequests(from: json, role: .authored, baseURL: baseURL)
    let item = try #require(parsed.first)
    #expect(parsed.count == 1)
    #expect(
      item.pullRequest.ref == PullRequestRef(owner: "org/team", repository: "app", number: 42))
    #expect(item.pullRequest.ref.id == "org/team/app#42")
    #expect(item.pullRequest.title == "Add GitLab support")
    #expect(item.pullRequest.author == "alice")
    #expect(
      item.pullRequest.url.absoluteString
        == "https://gitlab.example.com/org/team/app/-/merge_requests/42")
    #expect(item.pullRequest.isDraft)
    #expect(item.pullRequest.hasConflicts)
    #expect(item.pullRequest.role == .authored)
    #expect(item.pullRequest.ci == .passing)
    #expect(item.pullRequest.updatedAt == GitHubParser.date(from: "2026-12-26T18:02:24Z"))
    #expect(item.authorID == 7)
    #expect(item.reviewerIDs == [12, 15])
    #expect(item.reviewerUsernames == ["bob", "carol"])
    #expect(item.sourceBranch == "feat/gitlab")
    #expect(item.targetBranch == "main")
  }

  @Test func parsesReviewRoleAndFallbackProjectRefFromWebURL() throws {
    let json = try jsonObject([
      mergeRequestObject(
        iid: 7,
        webURL: "https://gitlab.example.com/a/b/c/service/-/merge_requests/7",
        fullReference: nil,
        updatedAt: nil
      )
    ])
    let item = try #require(
      try GitLabParser.mergeRequests(from: json, role: .reviewRequested, baseURL: baseURL).first)
    #expect(item.pullRequest.role == .reviewRequested)
    #expect(
      item.pullRequest.ref == PullRequestRef(owner: "a/b/c", repository: "service", number: 7))
    #expect(item.pullRequest.updatedAt == nil)
    #expect(!item.pullRequest.isDraft)
    #expect(!item.pullRequest.hasConflicts)
  }

  @Test func usesFallbackProjectPathWhenReferencesMissing() throws {
    let json = try jsonObject([
      mergeRequestObject(
        iid: 9,
        webURL: "https://gitlab.example.com/custom/path/9",
        fullReference: nil
      )
    ])
    let item = try #require(
      try GitLabParser.mergeRequests(
        from: json, role: .authored, baseURL: baseURL, fallbackProjectPath: "org/sub/repo"
      ).first)
    #expect(item.pullRequest.ref == PullRequestRef(owner: "org/sub", repository: "repo", number: 9))
  }

  // MARK: Pipeline / CI mapping

  private struct PipelineCase: Sendable {
    let status: String?
    let expected: CIState
  }

  @Test(arguments: [
    PipelineCase(status: "success", expected: .passing),
    PipelineCase(status: "failed", expected: .failing),
    PipelineCase(status: "canceled", expected: .failing),
    PipelineCase(status: "cancelled", expected: .failing),
    PipelineCase(status: "running", expected: .pending),
    PipelineCase(status: "pending", expected: .pending),
    PipelineCase(status: "created", expected: .pending),
    PipelineCase(status: "waiting_for_resource", expected: .pending),
    PipelineCase(status: "preparing", expected: .pending),
    PipelineCase(status: "scheduled", expected: .pending),
    PipelineCase(status: "manual", expected: .none),
    PipelineCase(status: "skipped", expected: .none),
    PipelineCase(status: "unknown_future_state", expected: .none),
    PipelineCase(status: nil, expected: .none),
  ])
  private func mapsPipelineStatuses(testCase: PipelineCase) throws {
    let json = try jsonObject([
      mergeRequestObject(headPipelineStatus: testCase.status)
    ])
    let item = try #require(
      try GitLabParser.mergeRequests(from: json, role: .authored, baseURL: baseURL).first)
    #expect(item.pullRequest.ci == testCase.expected)
  }

  @Test func nullHeadPipelineFallsBackToPipelineStatusOrNone() throws {
    let withFallback = try jsonObject([
      mergeRequestObject(headPipelineStatus: NSNull(), pipelineStatus: "running")
    ])
    let withoutFallback = try jsonObject([
      mergeRequestObject(headPipelineStatus: NSNull())
    ])
    let itemA = try #require(
      try GitLabParser.mergeRequests(from: withFallback, role: .authored, baseURL: baseURL).first)
    let itemB = try #require(
      try GitLabParser.mergeRequests(from: withoutFallback, role: .authored, baseURL: baseURL)
        .first)
    #expect(itemA.pullRequest.ci == .pending)
    #expect(itemB.pullRequest.ci == .none)
  }

  // MARK: Conflicts and Draft

  @Test func detectsConflictsFromFlagsAndStatuses() throws {
    let flag = try jsonObject([mergeRequestObject(hasConflicts: true)])
    let detailed = try jsonObject([mergeRequestObject(detailedMergeStatus: "conflict")])
    let legacy = try jsonObject([mergeRequestObject(mergeStatus: "cannot_be_merged")])
    let clean = try jsonObject([
      mergeRequestObject(
        hasConflicts: false, detailedMergeStatus: "mergeable", mergeStatus: "can_be_merged")
    ])

    #expect(
      try #require(
        GitLabParser.mergeRequests(from: flag, role: .authored, baseURL: baseURL).first
      ).pullRequest.hasConflicts)
    #expect(
      try #require(
        GitLabParser.mergeRequests(from: detailed, role: .authored, baseURL: baseURL).first
      ).pullRequest.hasConflicts)
    #expect(
      try #require(
        GitLabParser.mergeRequests(from: legacy, role: .authored, baseURL: baseURL).first
      ).pullRequest.hasConflicts)
    #expect(
      !(try #require(
        GitLabParser.mergeRequests(from: clean, role: .authored, baseURL: baseURL).first
      ).pullRequest.hasConflicts))
  }

  @Test func detectsDraftFromDraftOrLegacyWorkInProgress() throws {
    let wip = try jsonObject([mergeRequestObject(workInProgress: true)])
    let draftFalseOverridesWip = try jsonObject([
      mergeRequestObject(draft: false, workInProgress: true)
    ])
    #expect(
      try #require(
        GitLabParser.mergeRequests(from: wip, role: .authored, baseURL: baseURL).first
      ).pullRequest.isDraft)
    #expect(
      !(try #require(
        GitLabParser.mergeRequests(
          from: draftFalseOverridesWip, role: .authored, baseURL: baseURL
        ).first
      ).pullRequest.isDraft))
  }

  // MARK: URL trust and malformed items

  @Test(arguments: [
    "http://gitlab.example.com/org/team/app/-/merge_requests/42",
    "https://evil.example/org/team/app/-/merge_requests/42",
    "https://gitlab.example.com.evil.example/org/team/app/-/merge_requests/42",
    "https://user:pass@gitlab.example.com/org/team/app/-/merge_requests/42",
    "https://gitlab.example.com:8443/org/team/app/-/merge_requests/42",
    "https://evil.example\\@gitlab.example.com/org/team/app/-/merge_requests/42",
    "https://gitlab.example.com/org/team/app/-/merge_requests/42\n",
  ])
  func rejectsUntrustedWebURLs(_ url: String) throws {
    let json = try jsonObject([mergeRequestObject(webURL: url)])
    #expect(try GitLabParser.mergeRequests(from: json, role: .authored, baseURL: baseURL).isEmpty)
  }

  @Test func acceptsCustomPortWhenConfiguredAndUppercaseHost() throws {
    let customBase = URL(string: "https://gitlab.acme.example:8443")!
    let matching = try jsonObject([
      mergeRequestObject(
        webURL: "https://GITLAB.ACME.EXAMPLE:8443/org/app/-/merge_requests/42",
        fullReference: "org/app!42")
    ])
    let wrongPort = try jsonObject([
      mergeRequestObject(
        webURL: "https://gitlab.acme.example/org/app/-/merge_requests/42",
        fullReference: "org/app!42")
    ])
    #expect(
      try GitLabParser.mergeRequests(from: matching, role: .authored, baseURL: customBase).count
        == 1)
    #expect(
      try GitLabParser.mergeRequests(from: wrongPort, role: .authored, baseURL: customBase).isEmpty)
  }

  @Test func skipsMalformedItemsAndDotSegmentProjects() throws {
    let json = try jsonObject([
      mergeRequestObject(iid: nil),
      mergeRequestObject(iid: 0),
      mergeRequestObject(iid: 2, title: nil),
      mergeRequestObject(iid: 3, authorUsername: nil),
      mergeRequestObject(iid: 4, webURL: nil),
      mergeRequestObject(
        iid: 5,
        webURL: "https://gitlab.example.com/a/../b/-/merge_requests/5",
        fullReference: "a/../b!5"),
      mergeRequestObject(
        iid: 6,
        webURL: "https://gitlab.example.com/./b/-/merge_requests/6",
        fullReference: "./b!6"),
      mergeRequestObject(iid: 7),
    ])
    let parsed = try GitLabParser.mergeRequests(from: json, role: .authored, baseURL: baseURL)
    #expect(parsed.map(\.pullRequest.ref.number) == [7])
  }

  @Test func throwsWhenTopLevelJSONIsNotAnArray() throws {
    let object = try #require(JSONValue(parsing: #"{"items":[]}"#))
    #expect(throws: PRMonitorError.unreadableResponse) {
      try GitLabParser.mergeRequests(from: object, role: .authored, baseURL: baseURL)
    }
  }

  @Test func sanitizesTruncatesAndPlaceholdersTitle() throws {
    let long = String(repeating: "z", count: 250)
    let json = try jsonObject([
      mergeRequestObject(iid: 1, title: "\u{202E}bad\u{0007}"),
      mergeRequestObject(iid: 2, title: "  \t\n  "),
      mergeRequestObject(iid: 3, title: long),
    ])
    let parsed = try GitLabParser.mergeRequests(from: json, role: .authored, baseURL: baseURL)
    #expect(
      parsed.map(\.pullRequest.title) == [
        "bad",
        "(no title)",
        String(repeating: "z", count: 200) + "…",
      ])
  }
}
