import DevHubCore
import Foundation
import Testing

@testable import PluginGitPRMonitor

struct GitHubParserTests {
  // MARK: Fixtures

  /// One search item as GitHub returns it. Passing `nil` omits the field.
  private func parserItem(
    number: Int? = 1,
    title: String? = "Fix login",
    login: String? = "ola",
    htmlURL: String? = "https://github.com/octo/hello/pull/1",
    repositoryURL: String? = "https://api.github.com/repos/octo/hello",
    pullRequest: Bool = true,
    draft: Bool? = nil,
    updatedAt: String? = "2026-12-26T18:02:24Z"
  ) -> [String: Any] {
    var item: [String: Any] = [:]
    if let number { item["number"] = number }
    if let title { item["title"] = title }
    if let login { item["user"] = ["login": login] }
    if let htmlURL { item["html_url"] = htmlURL }
    if let repositoryURL { item["repository_url"] = repositoryURL }
    if let draft { item["draft"] = draft }
    if let updatedAt { item["updated_at"] = updatedAt }
    if pullRequest { item["pull_request"] = ["url": "https://api.github.com/pulls/1"] }
    return item
  }

  private func parserJSON(_ object: [String: Any]) throws -> JSONValue {
    let data = try JSONSerialization.data(withJSONObject: object)
    return try #require(JSONValue(parsing: data))
  }

  private func parserSearch(_ items: [[String: Any]]) throws -> JSONValue {
    try parserJSON(["items": items])
  }

  /// `{"status": ..., "conclusion": ...}` from `"status/conclusion"`, or just `"status"`.
  private func parserCheckRun(_ text: String) -> [String: Any] {
    let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
    var run: [String: Any] = ["status": parts[0]]
    if parts.count == 2 { run["conclusion"] = parts[1] }
    return run
  }

  private func parserCheckRuns(_ texts: [String]) throws -> JSONValue {
    try parserJSON(["check_runs": texts.map(parserCheckRun)])
  }

  private func parserStatuses(_ states: [String]) throws -> JSONValue {
    try parserJSON([
      "state": "success",
      "statuses": states.map { ["state": $0] },
      "total_count": states.count,
    ])
  }

  // MARK: Search hits

  @Test func searchHitParsesEveryField() throws {
    let json = try parserSearch([parserItem(draft: true)])
    let hits = try GitHubParser.searchHits(from: json)

    let hit = try #require(hits.first)
    #expect(hits.count == 1)
    #expect(hit.ref == PullRequestRef(owner: "octo", repository: "hello", number: 1))
    #expect(hit.ref.id == "octo/hello#1")
    #expect(hit.title == "Fix login")
    #expect(hit.author == "ola")
    #expect(hit.url.absoluteString == "https://github.com/octo/hello/pull/1")
    #expect(hit.isDraft)
    #expect(hit.updatedAt == GitHubParser.date(from: "2026-12-26T18:02:24Z"))
  }

  @Test func searchHitDefaultsToNotDraftAndNoDate() throws {
    let json = try parserSearch([parserItem(updatedAt: nil)])
    let hit = try #require(try GitHubParser.searchHits(from: json).first)
    #expect(!hit.isDraft)
    #expect(hit.updatedAt == nil)
  }

  @Test func searchHitSkipsPlainIssues() throws {
    let json = try parserSearch([
      parserItem(number: 2, pullRequest: false),
      parserItem(number: 3),
    ])
    let hits = try GitHubParser.searchHits(from: json)
    #expect(hits.map(\.ref.number) == [3])
  }

  @Test func searchHitSkipsURLsOutsideGitHubHTTPS() throws {
    let urls = [
      "https://evil.example/octo/hello/pull/1",
      "http://github.com/octo/hello/pull/1",
      "https://user:pw@github.com/octo/hello/pull/1",
      "https://github.com:8443/octo/hello/pull/1",
      "https://github.com.evil.example/octo/hello/pull/1",
    ]
    for url in urls {
      let json = try parserSearch([parserItem(htmlURL: url)])
      #expect(try GitHubParser.searchHits(from: json).isEmpty, "accepted \(url)")
    }
  }

  @Test func searchHitAcceptsUppercaseGitHubHost() throws {
    let json = try parserSearch([parserItem(htmlURL: "https://GITHUB.com/octo/hello/pull/1")])
    #expect(try GitHubParser.searchHits(from: json).count == 1)
  }

  @Test func searchHitSkipsMalformedItemsButKeepsValidOnes() throws {
    let json = try parserSearch([
      parserItem(number: nil, title: "No number"),
      parserItem(number: 2, title: nil),
      parserItem(number: 3, login: nil),
      parserItem(number: 4, repositoryURL: nil),
      parserItem(number: 5, htmlURL: nil),
      parserItem(number: 6),
    ])
    let hits = try GitHubParser.searchHits(from: json)
    #expect(hits.map(\.ref.number) == [6])
  }

  @Test func searchHitSkipsRepositoryURLWithDotSegments() throws {
    // Whether or not URLComponents normalizes the path, these must never produce a `..` owner
    // or repository, so the item is dropped.
    let urls = [
      "https://api.github.com/repos/../hello",
      "https://api.github.com/repos/octo/..",
      "https://api.github.com/repos/./hello",
    ]
    for url in urls {
      let json = try parserSearch([parserItem(repositoryURL: url)])
      #expect(try GitHubParser.searchHits(from: json).isEmpty, "accepted \(url)")
    }
  }

  @Test func searchHitsThrowWithoutItems() throws {
    let json = try #require(JSONValue(parsing: "{}"))
    #expect(throws: PRMonitorError.unreadableResponse) {
      try GitHubParser.searchHits(from: json)
    }
  }

  @Test func searchHitsReturnEmptyForNoItems() throws {
    let json = try parserSearch([])
    #expect(try GitHubParser.searchHits(from: json).isEmpty)
  }

  @Test func searchHitStripsControlAndBidiCharacters() throws {
    let json = try parserSearch([parserItem(title: "\u{202E}evil\u{0007}")])
    let hit = try #require(try GitHubParser.searchHits(from: json).first)
    #expect(hit.title == "evil")
  }

  @Test func searchHitTruncatesLongTitles() throws {
    let long = String(repeating: "a", count: 300)
    let json = try parserSearch([parserItem(title: long)])
    let hit = try #require(try GitHubParser.searchHits(from: json).first)
    #expect(hit.title == String(repeating: "a", count: 200) + "…")
  }

  @Test func searchHitTrimsTitleWhitespace() throws {
    let json = try parserSearch([parserItem(title: "  Fix login \n")])
    let hit = try #require(try GitHubParser.searchHits(from: json).first)
    #expect(hit.title == "Fix login")
  }

  @Test func searchHitUsesPlaceholderForWhitespaceOnlyTitle() throws {
    let json = try parserSearch([parserItem(title: " \n\t  ")])
    let hit = try #require(try GitHubParser.searchHits(from: json).first)
    #expect(hit.title == "(no title)")
  }

  // MARK: Details

  private func detailsJSON(
    sha: String? = "0123abcdef", mergeable: Any? = true, state: String? = "clean",
    draft: Bool? = nil
  ) throws -> JSONValue {
    var object: [String: Any] = [:]
    if let sha { object["head"] = ["sha": sha] }
    if let mergeable { object["mergeable"] = mergeable }
    if let state { object["mergeable_state"] = state }
    if let draft { object["draft"] = draft }
    return try parserJSON(object)
  }

  @Test func detailsParsesHeadSHA() throws {
    let details = try GitHubParser.details(from: detailsJSON(sha: "ABCDEF0123"))
    #expect(details.headSHA == "ABCDEF0123")
    #expect(!details.hasConflicts)
    #expect(!details.isDraft)
  }

  @Test func detailsDirtyStateMeansConflicts() throws {
    let details = try GitHubParser.details(from: detailsJSON(state: "dirty"))
    #expect(details.hasConflicts)
  }

  @Test func detailsMergeableFalseMeansConflicts() throws {
    let details = try GitHubParser.details(
      from: detailsJSON(mergeable: false, state: "blocked"))
    #expect(details.hasConflicts)
  }

  @Test(arguments: ["clean", "unknown"])
  func detailsNullMergeableIsNotAConflict(state: String) throws {
    let details = try GitHubParser.details(
      from: detailsJSON(mergeable: NSNull(), state: state))
    #expect(!details.hasConflicts)
  }

  @Test func detailsReadsDraftFlag() throws {
    let details = try GitHubParser.details(from: detailsJSON(draft: true))
    #expect(details.isDraft)
  }

  @Test func detailsRejectsMissingSHA() throws {
    let json = try detailsJSON(sha: nil)
    #expect(throws: PRMonitorError.unreadableResponse) {
      try GitHubParser.details(from: json)
    }
  }

  @Test(arguments: ["", "xyz123", "0123 abc", "g123abc"])
  func detailsRejectsNonHexSHA(sha: String) throws {
    let json = try detailsJSON(sha: sha)
    #expect(throws: PRMonitorError.unreadableResponse) {
      try GitHubParser.details(from: json)
    }
  }

  @Test func detailsRejectsOverlongSHA() throws {
    let json = try detailsJSON(sha: String(repeating: "a", count: 65))
    #expect(throws: PRMonitorError.unreadableResponse) {
      try GitHubParser.details(from: json)
    }
  }

  // MARK: CI state

  private struct ParserCheckCase: Sendable {
    /// `"status"` or `"status/conclusion"` per check run.
    let runs: [String]
    let expected: CIState
  }

  private static let checkRunCases: [ParserCheckCase] = [
    .init(runs: ["completed/success", "completed/success"], expected: .passing),
    .init(runs: ["completed/success", "completed/failure"], expected: .failing),
    .init(runs: ["completed/success", "in_progress"], expected: .pending),
    .init(runs: ["queued", "completed/success"], expected: .pending),
    .init(runs: ["completed/failure", "in_progress"], expected: .failing),
    .init(runs: ["completed/neutral", "completed/skipped"], expected: .passing),
    .init(runs: ["completed/cancelled"], expected: .failing),
    .init(runs: ["completed/timed_out"], expected: .failing),
    .init(runs: ["completed/action_required"], expected: .failing),
    .init(runs: ["completed/startup_failure"], expected: .failing),
    .init(runs: ["completed/stale"], expected: .none),
    .init(runs: ["completed"], expected: .none),
    .init(runs: [], expected: .none),
  ]

  @Test(arguments: checkRunCases)
  private func ciStateFromCheckRuns(testCase: ParserCheckCase) throws {
    let state = GitHubParser.ciState(
      checkRuns: try parserCheckRuns(testCase.runs), combinedStatus: nil)
    #expect(state == testCase.expected)
  }

  @Test func ciStateIsNoneWhenNothingIsKnown() {
    #expect(GitHubParser.ciState(checkRuns: nil, combinedStatus: nil) == .none)
  }

  @Test(arguments: [["success"]])
  func ciStateFromPassingStatus(states: [String]) throws {
    let state = GitHubParser.ciState(
      checkRuns: nil, combinedStatus: try parserStatuses(states))
    #expect(state == .passing)
  }

  @Test(arguments: [["failure"], ["error"]])
  func ciStateFromFailingStatus(states: [String]) throws {
    let state = GitHubParser.ciState(
      checkRuns: nil, combinedStatus: try parserStatuses(states))
    #expect(state == .failing)
  }

  @Test func ciStateFromPendingStatus() throws {
    let state = GitHubParser.ciState(
      checkRuns: nil, combinedStatus: try parserStatuses(["pending"]))
    #expect(state == .pending)
  }

  @Test func ciStateIgnoresCombinedStateWithoutStatuses() throws {
    // GitHub reports "pending" for a commit that has no statuses at all. That must not
    // make the commit look busy.
    let combined = try parserJSON(["state": "pending", "statuses": [], "total_count": 0])
    #expect(GitHubParser.ciState(checkRuns: nil, combinedStatus: combined) == .none)
  }

  @Test func ciStateIgnoresCombinedStateField() throws {
    let combined = try parserJSON([
      "state": "failure",
      "statuses": [["state": "success"]],
      "total_count": 1,
    ])
    #expect(GitHubParser.ciState(checkRuns: nil, combinedStatus: combined) == .passing)
  }

  @Test func ciStateFailingCheckRunOutranksPassingStatus() throws {
    let state = GitHubParser.ciState(
      checkRuns: try parserCheckRuns(["completed/success"]),
      combinedStatus: try parserStatuses(["failure"]))
    #expect(state == .failing)
  }

  @Test func ciStatePendingStatusOutranksPassingCheckRun() throws {
    let state = GitHubParser.ciState(
      checkRuns: try parserCheckRuns(["completed/success"]),
      combinedStatus: try parserStatuses(["pending"]))
    #expect(state == .pending)
  }

  @Test(arguments: [
    "{}", "[]", "\"failure\"", "[{\"status\":\"completed\",\"conclusion\":\"failure\"}]",
  ])
  func ciStateIgnoresUnparseableShapes(text: String) throws {
    let shape = try #require(JSONValue(parsing: text))
    #expect(GitHubParser.ciState(checkRuns: shape, combinedStatus: nil) == .none)
    #expect(GitHubParser.ciState(checkRuns: nil, combinedStatus: shape) == .none)
  }

  // MARK: Dates

  @Test func dateParsesWholeSeconds() throws {
    let date = try #require(GitHubParser.date(from: "2026-12-26T18:02:24Z"))
    #expect(date.timeIntervalSince1970 == 1_798_308_144)
  }

  @Test func dateParsesFractionalSeconds() throws {
    let date = try #require(GitHubParser.date(from: "2026-12-26T18:02:24.123Z"))
    #expect(abs(date.timeIntervalSince1970 - 1_798_308_144.123) < 0.001)
  }

  @Test func dateRejectsGarbageAndNil() {
    #expect(GitHubParser.date(from: "yesterday") == nil)
    #expect(GitHubParser.date(from: "") == nil)
    #expect(GitHubParser.date(from: nil) == nil)
  }
}
