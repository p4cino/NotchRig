import Foundation
import Synchronization
import Testing

@testable import PluginAIQuota

/// One `token_count` event as the Codex CLI writes it.
private func event(
  at timestamp: String = "2026-12-23T10:00:00.000Z", primary: String? = nil,
  secondary: String? = nil, key: String = "payload"
) -> String {
  let limits = [
    primary.map { #""primary":\#($0)"# }, secondary.map { #""secondary":\#($0)"# },
  ].compactMap { $0 }.joined(separator: ",")
  let inner = #"{"type":"token_count","info":{"total":1},"rate_limits":{\#(limits)}}"#
  return key == "payload"
    ? #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":\#(inner)}"#
    : #"{"timestamp":"\#(timestamp)","\#(key)":\#(inner)}"#
}

private func absolute(_ percent: Double, minutes: Int, resetsAt: Int) -> String {
  #"{"used_percent":\#(percent),"window_minutes":\#(minutes),"resets_at":\#(resetsAt)}"#
}

private let eventTime = Date(timeIntervalSince1970: 1_798_020_000)  // 2026-12-23T10:00:00Z
private let fileDate = Date(timeIntervalSince1970: 1_798_000_000)

struct RolloutParserTests {
  @Test func readsAbsoluteResetsAndNamesWindowsByTheirLength() throws {
    let end = 1_798_030_000
    let text = event(
      primary: absolute(42.5, minutes: 300, resetsAt: end),
      secondary: absolute(10, minutes: 10080, resetsAt: end + 100_000))
    let limits = try #require(RolloutParser.latestLimits(in: text, modifiedAt: fileDate))
    #expect(limits.at == eventTime)
    #expect(limits.windows.map(\.id) == ["5h", "weekly"])
    #expect(limits.windows.map(\.label) == ["5-hour", "Weekly"])
    #expect(limits.windows[0].percent == 43)
    #expect(limits.windows[0].resetsAt == Date(timeIntervalSince1970: TimeInterval(end)))
    #expect(limits.windows[1].usedFraction == 0.1)
  }

  @Test func relativeResetsCountFromTheEventNotFromTheReadTime() throws {
    let text = event(primary: #"{"used_percent":50,"window_minutes":300,"resets_in_seconds":3600}"#)
    // However late the file is read, the same event gives the same end.
    let first = try #require(RolloutParser.latestLimits(in: text, modifiedAt: fileDate))
    let later = try #require(
      RolloutParser.latestLimits(in: text, modifiedAt: fileDate.addingTimeInterval(7 * 86_400)))
    #expect(first.windows[0].resetsAt == eventTime.addingTimeInterval(3600))
    #expect(later.windows[0].resetsAt == first.windows[0].resetsAt)
  }

  @Test func acceptsCamelCaseAndTheOlderMessageLayout() throws {
    let camel = #"{"usedPercent":20,"windowDurationMins":90,"resetsAt":1798030000}"#
    for key in ["payload", "msg", "top"] {
      let text = event(primary: camel, key: key == "top" ? "rate_limits_holder" : key)
      let direct =
        key == "top"
        ? #"{"timestamp":"2026-12-23T10:00:00Z","rate_limits":{"primary":\#(camel)}}"# : text
      let limits = try #require(RolloutParser.latestLimits(in: direct, modifiedAt: fileDate))
      #expect(limits.windows.first?.id == "90m")
      #expect(limits.windows.first?.label == "90-minute")
      #expect(limits.windows.first?.percent == 20)
    }
  }

  @Test func theNewestEventWinsWhereverItIsInTheFile() throws {
    let older = event(
      at: "2026-12-23T08:00:00Z", primary: absolute(10, minutes: 300, resetsAt: 1_798_030_000))
    let newer = event(
      at: "2026-12-23T09:00:00Z", primary: absolute(70, minutes: 300, resetsAt: 1_798_030_000))
    for text in [older + "\n" + newer, newer + "\n" + older] {
      let limits = try #require(RolloutParser.latestLimits(in: text, modifiedAt: fileDate))
      #expect(limits.windows[0].percent == 70)
    }
  }

  @Test func skipsGarbageTruncatedAndHugeLines() throws {
    let good = event(primary: absolute(33, minutes: 300, resetsAt: 1_798_030_000))
    let huge =
      #"{"rate_limits":"\#(String(repeating: "x", count: RolloutLimits.maximumLineBytes))"}"#
    let text = [
      "not json rate_limits", #"{"rate_limits":"#, #"{"payload":{"rate_limits":{"primary":{}}}}"#,
      #"{"payload":{"rate_limits":{"primary":{"used_percent":"high"}}}}"#, huge, good,
      String(good.dropLast(9)),
    ].joined(separator: "\n")
    let limits = try #require(RolloutParser.latestLimits(in: text, modifiedAt: fileDate))
    #expect(limits.windows.map(\.percent) == [33])
  }

  @Test func windowsOfTheSameLengthKeepDistinctIds() throws {
    let text = event(
      primary: absolute(10, minutes: 10080, resetsAt: 1_798_030_000),
      secondary: absolute(90, minutes: 10080, resetsAt: 1_798_030_000))
    let limits = try #require(RolloutParser.latestLimits(in: text, modifiedAt: fileDate))
    #expect(limits.windows.map(\.id) == ["weekly-primary", "weekly-secondary"])
  }

  @Test func eventsWithoutRateLimitsYieldNothing() {
    let text = #"{"type":"event_msg","payload":{"type":"agent_message","message":"hello"}}"#
    #expect(RolloutParser.latestLimits(in: text, modifiedAt: fileDate) == nil)
    #expect(RolloutParser.latestLimits(in: "", modifiedAt: fileDate) == nil)
  }

  @Test func fallsBackToTheFileDateWithoutATimestamp() throws {
    let text =
      #"{"payload":{"rate_limits":{"primary":{"used_percent":5,"window_minutes":300}}}}"#
    let limits = try #require(RolloutParser.latestLimits(in: text, modifiedAt: fileDate))
    #expect(limits.at == fileDate)
    #expect(limits.windows[0].resetsAt == nil)
  }

  @Test func neverKeepsConversationText() throws {
    let text = #"""
      {"timestamp":"2026-12-23T10:00:00Z","payload":{"type":"token_count","note":"sk-live-TOPSECRET","rate_limits":{"primary":{"used_percent":5,"window_minutes":300,"resets_at":1798030000}}}}
      """#
    let limits = try #require(RolloutParser.latestLimits(in: text, modifiedAt: fileDate))
    #expect(!"\(limits)".contains("TOPSECRET"))
  }
}

private final class FakeRolloutSource: RolloutSource {
  let tails: [RolloutTail]
  let error: QuotaError?
  let directories = Mutex<[String]>([])

  init(tails: [RolloutTail] = [], error: QuotaError? = nil) {
    self.tails = tails
    self.error = error
  }

  func recentTails(in directory: String, limit: Int) async throws -> [RolloutTail] {
    directories.withLock { $0.append(directory) }
    if let error { throw error }
    return Array(tails.prefix(limit))
  }
}

struct CodexRolloutProviderTests {
  private func provider(
    _ source: FakeRolloutSource, directory: String = "/Users/me/.codex/sessions"
  ) -> CodexRolloutProvider {
    CodexRolloutProvider(source: source, directory: directory)
  }

  private func tail(_ text: String, modified: TimeInterval = 1_798_000_000) -> RolloutTail {
    RolloutTail(text: text, modifiedAt: Date(timeIntervalSince1970: modified))
  }

  @Test func reportsTheWindowsOfTheNewestEventAcrossFiles() async throws {
    let old = event(
      at: "2026-12-23T08:00:00Z", primary: absolute(90, minutes: 300, resetsAt: 1_798_040_000))
    let new = event(
      at: "2026-12-23T10:00:00Z", primary: absolute(20, minutes: 300, resetsAt: 1_798_040_000),
      secondary: absolute(5, minutes: 10080, resetsAt: 1_798_500_000))
    let source = FakeRolloutSource(tails: [tail(old), tail(new)])
    let now = Date(timeIntervalSince1970: 1_798_025_000)
    let reading = try await provider(source).fetch(now: now)
    #expect(reading.windows.map(\.percent) == [20, 5])
    #expect(reading.observedAt == eventTime)
    #expect(reading.fetchedAt == now)
  }

  @Test func dropsWindowsThatHaveResetSinceTheLastEvent() async throws {
    let text = event(
      primary: absolute(95, minutes: 300, resetsAt: 1_798_021_000),
      secondary: absolute(40, minutes: 10080, resetsAt: 1_798_600_000))
    let source = FakeRolloutSource(tails: [tail(text)])
    let reading = try await provider(source).fetch(now: Date(timeIntervalSince1970: 1_798_030_000))
    // The 5-hour window ended; what the log says about it is history, not usage.
    #expect(reading.windows.map(\.id) == ["weekly"])
  }

  @Test func aLogWhoseWindowsAllEndedGivesAnEmptyReading() async throws {
    let text = event(primary: absolute(95, minutes: 300, resetsAt: 1_798_021_000))
    let reading = try await provider(FakeRolloutSource(tails: [tail(text)]))
      .fetch(now: Date(timeIntervalSince1970: 1_798_090_000))
    #expect(reading.windows.isEmpty)
  }

  @Test func logsWithoutRateLimitsAreExplained() async throws {
    let source = FakeRolloutSource(tails: [tail(#"{"payload":{"type":"agent_message"}}"#)])
    do {
      _ = try await provider(source).fetch(now: quotaNow)
      Issue.record("expected a failure")
    } catch let error as QuotaError {
      #expect(error.description.contains("ChatGPT plan"))
      #expect(!error.needsUserAction)
    }
  }

  @Test func theSourceErrorsPassThrough() async throws {
    for error in [QuotaError.accessDenied, .noData("No Codex session files found in that folder.")]
    {
      await #expect(throws: error) {
        try await provider(FakeRolloutSource(error: error)).fetch(now: quotaNow)
      }
    }
  }

  @Test(arguments: ["", "relative/path", "~/.codex/sessions", "/a/../etc", "/"])
  func readsNothingFromAFolderThatIsNotAnAbsolutePath(_ path: String) async throws {
    let source = FakeRolloutSource()
    await #expect(throws: QuotaError.notConfigured("the Codex log folder")) {
      try await provider(source, directory: path).fetch(now: quotaNow)
    }
    #expect(source.directories.withLock { $0 }.isEmpty)
  }
}
