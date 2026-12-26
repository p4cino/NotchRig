import Foundation
import Testing

@testable import PluginGitPRMonitor

struct PRMonitorConfigurationTests {
  private func configuration(repositories: String) -> PRMonitorConfiguration {
    var configuration = PRMonitorConfiguration()
    configuration.repositories = repositories
    return configuration
  }

  // MARK: Defaults and interval

  @Test func defaultsAreConservative() {
    let configuration = PRMonitorConfiguration()
    #expect(configuration.refreshInterval == 120)
    #expect(configuration.repositories == "")
    #expect(configuration.includeAuthored)
    #expect(configuration.includeReviewRequests)
    #expect(!configuration.isConnected)
    #expect(configuration.interval == 120)
  }

  private struct ConfigIntervalCase: Sendable {
    let refreshInterval: Int
    let expected: TimeInterval
  }

  @Test(arguments: [
    ConfigIntervalCase(refreshInterval: 10, expected: 60),
    ConfigIntervalCase(refreshInterval: 99_999, expected: 3600),
    ConfigIntervalCase(refreshInterval: 90, expected: 90),
  ])
  private func intervalIsClamped(testCase: ConfigIntervalCase) {
    var configuration = PRMonitorConfiguration()
    configuration.refreshInterval = testCase.refreshInterval
    #expect(configuration.interval == testCase.expected)
  }

  // MARK: Persistence

  @Test func jsonRoundTripKeepsEveryField() throws {
    var configuration = PRMonitorConfiguration()
    configuration.refreshInterval = 300
    configuration.repositories = "apple/swift, octo/hello"
    configuration.includeAuthored = false
    configuration.includeReviewRequests = false
    configuration.isConnected = true

    let data = try JSONEncoder().encode(configuration)
    let decoded = try JSONDecoder().decode(PRMonitorConfiguration.self, from: data)
    #expect(decoded == configuration)
  }

  @Test func emptyObjectDecodesToDefaults() throws {
    let decoded = try JSONDecoder().decode(
      PRMonitorConfiguration.self, from: Data("{}".utf8))
    #expect(decoded == PRMonitorConfiguration())
  }

  @Test func wrongTypesFallBackFieldByField() throws {
    let json = #"{"refreshInterval":"x","includeAuthored":false,"extra":1}"#
    let decoded = try JSONDecoder().decode(PRMonitorConfiguration.self, from: Data(json.utf8))
    #expect(!decoded.includeAuthored)
    #expect(decoded.refreshInterval == 120)
    #expect(decoded.includeReviewRequests)
    #expect(!decoded.isConnected)
  }

  // MARK: Repository list

  @Test func repositoryListSplitsOnCommasSpacesAndNewLines() {
    let configuration = configuration(repositories: "apple/swift,octo/hello  foo/bar\nx/y\tz/w")
    #expect(configuration.repositoryList == ["apple/swift", "octo/hello", "foo/bar", "x/y", "z/w"])
  }

  @Test func repositoryListDropsInvalidEntries() {
    let configuration = configuration(repositories: "apple/swift foo a/b/c /x")
    #expect(configuration.repositoryList == ["apple/swift"])
  }

  @Test func repositoryListDedupesCaseInsensitivelyKeepingFirst() {
    let configuration = configuration(repositories: "Apple/Swift apple/swift APPLE/SWIFT octo/hi")
    #expect(configuration.repositoryList == ["Apple/Swift", "octo/hi"])
  }

  @Test func repositoryListCapsAtMaximum() {
    let entries = (1...25).map { "o/r\($0)" }.joined(separator: " ")
    let list = configuration(repositories: entries).repositoryList
    #expect(list.count == PRMonitorConfiguration.maximumRepositories)
    #expect(list.count == 20)
    #expect(list.first == "o/r1")
    #expect(list.last == "o/r20")
  }

  @Test func invalidRepositoryEntriesAreListed() {
    let configuration = configuration(
      repositories: "foo a/b/c /x x/ owner/na$me apple/swift ../x")
    #expect(
      configuration.invalidRepositoryEntries == ["foo", "a/b/c", "/x", "x/", "owner/na$me", "../x"])
  }

  @Test func whitespaceSplitsAnEntryWithAnInnerSpace() {
    // "a b/c" is two entries once split on whitespace: "a" is invalid, "b/c" is valid.
    let configuration = configuration(repositories: "a b/c")
    #expect(configuration.invalidRepositoryEntries == ["a"])
    #expect(configuration.repositoryList == ["b/c"])
  }

  @Test(arguments: ["../x", "x/..", "./x", "x/.", "../.."])
  func dotSegmentsAreNotRepositoryNames(text: String) {
    #expect(!PRMonitorConfiguration.isValidRepository(text))
    #expect(configuration(repositories: text).repositoryList.isEmpty)
    #expect(configuration(repositories: text).invalidRepositoryEntries == [text])
  }

  @Test(arguments: ["apple/swift", "a.b/c_d-e"])
  func validRepositoryIsAccepted(text: String) {
    #expect(PRMonitorConfiguration.isValidRepository(text))
  }

  @Test(arguments: ["", "foo", "a/", "/b", "a/b/c", "a/b c", "é/é", "owner/na$me"])
  func invalidRepositoryIsRejected(text: String) {
    #expect(!PRMonitorConfiguration.isValidRepository(text))
  }

  @Test func fetchOptionsMirrorTheSettings() {
    var configuration = configuration(repositories: "apple/swift foo octo/hello")
    configuration.includeAuthored = false
    configuration.includeReviewRequests = true

    let options = configuration.fetchOptions
    #expect(options.repositories == ["apple/swift", "octo/hello"])
    #expect(!options.includeAuthored)
    #expect(options.includeReviewRequests)
  }

  // MARK: Values

  @Test func pullRequestRefIDUsesOwnerRepositoryAndNumber() {
    let ref = PullRequestRef(owner: "apple", repository: "swift", number: 42)
    #expect(ref.id == "apple/swift#42")
    #expect(ref.description == "apple/swift#42")
  }

  @Test func ciStateOrdersFromLeastToMostUrgent() {
    #expect(CIState.none < .passing)
    #expect(CIState.passing < .pending)
    #expect(CIState.pending < .failing)
    #expect(
      [CIState.failing, .none, .pending, .passing].sorted() == [
        .none, .passing, .pending, .failing,
      ])
    #expect(max(CIState.passing, CIState.pending) == .pending)
  }
}
