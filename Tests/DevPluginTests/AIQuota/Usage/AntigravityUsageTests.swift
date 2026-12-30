import Foundation
import Synchronization
import Testing

@testable import PluginAIQuota

/// Serves made-up conversation rows.
final class AIUsageFakeConversations: AntigravityConversationStore {
  private let state = Mutex<
    (files: [String: [[UInt8]]], enumerated: [String], limits: [(Int, Int)])
  >(
    ([:], [], []))

  init(_ files: [String: [[UInt8]]] = [:]) { state.withLock { $0.files = files } }

  var enumerated: [String] { state.withLock { $0.enumerated } }
  var limits: [(rows: Int, bytes: Int)] {
    state.withLock { $0.limits.map { (rows: $0.0, bytes: $0.1) } }
  }

  func conversations(limits: UsageScanLimits) throws -> [UsageSourceFile] {
    state.withLock { state in
      state.files.keys.sorted().map {
        UsageSourceFile(key: $0, fingerprint: UsageFileFingerprint(size: 10, modified: 1))
      }
    }
  }

  func enumerateGenerationBlobs(
    of key: String, maximumRows: Int, maximumBytes: Int, _ body: ([UInt8]) -> Bool
  ) throws {
    let rows = state.withLock { state -> [[UInt8]] in
      state.enumerated.append(key)
      state.limits.append((maximumRows, maximumBytes))
      return state.files[key] ?? []
    }
    for row in rows.prefix(maximumRows) where !body(row) { return }
  }
}

@Suite("AntigravityUsage")
struct AntigravityUsageTests {
  private let seconds: UInt32 = 1_798_024_966
  private var id: String { AIUsageProto.responseID(seconds: seconds) }

  // MARK: Response id

  @Test func theResponseIdStartsWithTheCreationTime() {
    #expect(AntigravityUsageParser.timestamp(fromResponseID: id) == 1_798_024_966)
    #expect(
      AntigravityUsageParser.timestamp(fromResponseID: "Bq8ra5WvKd7cxs0PjNzUOA") == 1_798_024_966)
  }

  @Test func theUrlSafeAlphabetIsAccepted() {
    // A first byte that makes the first character `-`, and one that makes it `_`.
    for time in [UInt32(1_700_000_000), 1_798_024_966, 2_000_000_000, 3_999_999_999] {
      let text = AIUsageProto.responseID(seconds: time)
      #expect(AntigravityUsageParser.timestamp(fromResponseID: text) == Int(time), "\(text)")
    }
  }

  @Test func aTimeOutsideAPlausibleRangeIsRefused() {
    for time in [UInt32(0), 1_000, 1_699_999_999, 4_000_000_001] {
      #expect(
        AntigravityUsageParser.timestamp(fromResponseID: AIUsageProto.responseID(seconds: time))
          == nil)
    }
  }

  @Test func aMalformedResponseIdHasNoTime() {
    #expect(AntigravityUsageParser.timestamp(fromResponseID: "") == nil)
    #expect(AntigravityUsageParser.timestamp(fromResponseID: "abc") == nil)
    #expect(AntigravityUsageParser.timestamp(fromResponseID: "!!!!!!!!") == nil)
    #expect(AntigravityUsageParser.timestamp(fromResponseID: "Bq8ra ") == nil)
  }

  // MARK: Rows

  @Test func readsInputOutputCacheModelAndTime() throws {
    let blob = AIUsageProto.row(responseID: id, uncached: 1_200, output: 300, cached: 8_000)
    let record = try #require(AntigravityUsageParser.record(from: blob, conversation: "conv-1"))

    #expect(record.source == .antigravity)
    #expect(record.uncachedInput == 1_200)
    #expect(record.cachedInput == 8_000)
    #expect(record.output == 300)
    #expect(record.reasoning == 0)
    #expect(record.cacheCreation == 0)
    #expect(record.timestamp == 1_798_024_966)
    #expect(record.model == "antigravity-m556")
    #expect(record.totalTokens == 9_500)
  }

  @Test func theRecordHoldsOnlyHashedIdentifiers() throws {
    let blob = AIUsageProto.row(responseID: id)
    let record = try #require(
      AntigravityUsageParser.record(from: blob, conversation: "conv-secret-name"))
    let text = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)

    #expect(!text.contains("conv-secret-name"))
    #expect(!text.contains(id))
    #expect(record.session == UsageHash.hex("antigravity-session:conv-secret-name"))
    #expect(record.id == UsageHash.hex("antigravity:" + id))
  }

  @Test func theSameResponseInTwoConversationsHasOneId() throws {
    let blob = AIUsageProto.row(responseID: id)
    let first = try #require(AntigravityUsageParser.record(from: blob, conversation: "a"))
    let second = try #require(AntigravityUsageParser.record(from: blob, conversation: "b"))
    #expect(first.id == second.id)
    #expect(first.session != second.session)
  }

  @Test func aMissingCacheCounterIsZero() throws {
    let blob = AIUsageProto.row(responseID: id, cached: nil)
    let record = try #require(AntigravityUsageParser.record(from: blob, conversation: "c"))
    #expect(record.cachedInput == 0)
  }

  @Test func aMissingInputCounterIsZeroWhenOutputIsThere() throws {
    let blob = AIUsageProto.row(responseID: id, uncached: nil, output: 5, cached: nil)
    let record = try #require(AntigravityUsageParser.record(from: blob, conversation: "c"))
    #expect(record.uncachedInput == 0)
    #expect(record.output == 5)
  }

  @Test func aRowWithoutAnyCounterIsNotAResponse() {
    let blob = AIUsageProto.row(responseID: id, uncached: nil, output: nil, cached: 10)
    #expect(AntigravityUsageParser.record(from: blob, conversation: "c") == nil)
  }

  @Test func theModelNameComesFromTheEnumText() throws {
    for (text, expected) in [
      ("MODEL_PLACEHOLDER_M530", "antigravity-m530"), ("MODEL_PLACEHOLDER_M7", "antigravity-m7"),
    ] {
      let blob = AIUsageProto.row(responseID: id, modelEnum: text)
      #expect(
        try #require(AntigravityUsageParser.record(from: blob, conversation: "c")).model == expected
      )
    }
  }

  @Test func withoutTheEnumTextTheModelNumberIsKeptNotInvented() throws {
    let blob = AIUsageProto.row(responseID: id, modelEnum: nil, modelNumber: 1_530)
    #expect(
      try #require(AntigravityUsageParser.record(from: blob, conversation: "c")).model
        == "antigravity-n1530")
  }

  @Test func aStrangeEnumTextFallsBackToTheNumber() throws {
    for text in [
      "WHATEVER", "MODEL_PLACEHOLDER_", "MODEL_PLACEHOLDER_M5 56", "MODEL_PLACEHOLDER_../x",
    ] {
      let blob = AIUsageProto.row(responseID: id, modelEnum: text, modelNumber: 1_001)
      #expect(
        try #require(AntigravityUsageParser.record(from: blob, conversation: "c")).model
          == "antigravity-n1001", "\(text)")
    }
  }

  @Test func unknownFieldsAreIgnored() throws {
    let blob = AIUsageProto.row(
      responseID: id,
      extra: AIUsageProto.field(500, varint: 9) + AIUsageProto.field(501, string: "later"))
    #expect(AntigravityUsageParser.record(from: blob, conversation: "c") != nil)
  }

  @Test func absurdCountersMakeTheRowUnusable() {
    let huge = AIUsageProto.row(responseID: id, uncached: AntigravityUsageParser.maximumTokens + 1)
    #expect(AntigravityUsageParser.record(from: huge, conversation: "c") == nil)
    let max = AIUsageProto.row(responseID: id, uncached: UInt64.max)
    #expect(AntigravityUsageParser.record(from: max, conversation: "c") == nil)
    let edge = AIUsageProto.row(responseID: id, uncached: AntigravityUsageParser.maximumTokens)
    #expect(AntigravityUsageParser.record(from: edge, conversation: "c") != nil)
  }

  @Test func corruptBlobsAreSkippedWithoutCrashing() {
    let good = AIUsageProto.row(responseID: id)
    let cases: [[UInt8]] = [
      [],
      [0xFF],
      [0x0A, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F],
      Array(good.prefix(good.count / 2)),
      Array(good.dropLast()),
      AIUsageProto.field(1, bytes: []),
      AIUsageProto.field(1, bytes: AIUsageProto.field(4, bytes: [0x08])),
      AIUsageProto.field(1, varint: 5),
      [UInt8](repeating: 0x80, count: 100),
    ]
    for blob in cases {
      #expect(AntigravityUsageParser.record(from: blob, conversation: "c") == nil)
    }
  }

  @Test func aResponseIdThatIsMissingOrTooLongMakesTheRowUnusable() {
    let missing = AIUsageProto.row(responseID: "")
    #expect(AntigravityUsageParser.record(from: missing, conversation: "c") == nil)
    let long = AIUsageProto.row(responseID: id + String(repeating: "A", count: 80))
    #expect(AntigravityUsageParser.record(from: long, conversation: "c") == nil)
  }

  // MARK: Source

  @Test func theSourceTurnsRowsIntoRecordsAndCountsTheBadOnes() throws {
    let store = AIUsageFakeConversations([
      "conv": [
        AIUsageProto.row(responseID: AIUsageProto.responseID(seconds: 1_798_000_001)),
        [0xFF, 0xFF],
        AIUsageProto.row(responseID: AIUsageProto.responseID(seconds: 1_798_000_002)),
        [],
      ]
    ])
    let source = AntigravityUsageSource(store: store)
    let file = try #require(try source.discover(limits: .standard).first)
    let result = try source.read(file, limits: .standard)

    #expect(result.records.count == 2)
    #expect(result.skippedRecords == 2)
    #expect(!result.isTruncated)
    #expect(Set(result.records.map(\.session)).count == 1)
  }

  @Test func theSourcePassesTheLimitsToTheReader() throws {
    let store = AIUsageFakeConversations(["conv": []])
    var limits = UsageScanLimits.standard
    limits.maximumRecordsPerFile = 10
    limits.maximumBytesPerRecord = 1_234
    let source = AntigravityUsageSource(store: store)
    _ = try source.read(try #require(try source.discover(limits: limits).first), limits: limits)
    #expect(store.limits.first?.rows == 11)
    #expect(store.limits.first?.bytes == 1_234)
  }

  @Test func theRecordCapTruncatesAFile() throws {
    let rows = (0..<8).map {
      AIUsageProto.row(responseID: AIUsageProto.responseID(seconds: 1_798_000_000 + UInt32($0)))
    }
    var limits = UsageScanLimits.standard
    limits.maximumRecordsPerFile = 5
    let source = AntigravityUsageSource(store: AIUsageFakeConversations(["conv": rows]))
    let result = try source.read(
      try #require(try source.discover(limits: limits).first), limits: limits)
    #expect(result.records.count == 5)
    #expect(result.isTruncated)
  }

  @Test func aFileOverTheSizeCapIsNotOpened() throws {
    let store = AIUsageFakeConversations(["conv": [AIUsageProto.row(responseID: id)]])
    var limits = UsageScanLimits.standard
    limits.maximumFileBytes = 5
    let source = AntigravityUsageSource(store: store)
    let file = UsageSourceFile(
      key: "conv", fingerprint: UsageFileFingerprint(size: 6, modified: 1))
    let result = try source.read(file, limits: limits)
    #expect(result.records.isEmpty)
    #expect(result.skippedRecords == 1)
    #expect(store.enumerated.isEmpty)
  }

  @Test func theWholePipelineFromRowsToBucketsWorks() async throws {
    let store = AIUsageFakeConversations([
      "conv-a": [AIUsageProto.row(responseID: id, uncached: 1_000, output: 100, cached: 4_000)],
      "conv-b": [AIUsageProto.row(responseID: id, uncached: 1_000, output: 100, cached: 4_000)],
    ])
    let service = UsageService(
      sources: [AntigravityUsageSource(store: store)], cacheStore: AIUsageMemoryStore(),
      priceStore: AIUsageMemoryStore(), http: AIUsageStubHTTP())
    var settings = AIUsageSettings()
    settings.modelAliasText = "antigravity-m556 = gemini-2.5-pro"
    let report = try await service.scan(
      settings: settings, now: aiUsageNow, calendar: aiUsageCalendar())

    // The same response seen in two conversation files counts once.
    #expect(report.aggregation.duplicateRecords == 1)
    #expect(report.sourceStatus[.antigravity] == .ready)
    #expect(report.aggregation.buckets.values.reduce(0) { $0 + $1.totalTokens } == 5_100)
  }
}
