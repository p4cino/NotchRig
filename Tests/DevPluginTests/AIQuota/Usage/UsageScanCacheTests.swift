import Foundation
import Testing

@testable import PluginAIQuota

@Suite("UsageScanCache")
struct UsageScanCacheTests {
  private func scan(
    _ source: AIUsageFakeSource, _ cache: inout UsageScanCache,
    limits: UsageScanLimits = .standard
  ) throws -> UsageScanOutcome {
    var failures: [String: UsageFileFingerprint] = [:]
    return try scan(source, &cache, limits: limits, failures: &failures)
  }

  private func scan(
    _ source: AIUsageFakeSource, _ cache: inout UsageScanCache,
    limits: UsageScanLimits = .standard, failures: inout [String: UsageFileFingerprint]
  ) throws -> UsageScanOutcome {
    try UsageScanner.scan(
      source, cache: &cache, limits: limits, failures: &failures, isCancelled: { false })
  }

  @Test func aFirstScanReadsEveryFile() throws {
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1")]),
      "b": aiUsageFile(records: [aiUsageRecord("2")]),
    ])
    var cache = UsageScanCache()
    let outcome = try scan(source, &cache)

    #expect(outcome.discovered == 2)
    #expect(outcome.read == 2)
    #expect(outcome.unchanged == 0)
    #expect(cache.allRecords.count == 2)
    #expect(Set(source.reads) == ["a", "b"])
  }

  @Test func anUnchangedFileIsNotReadAgain() throws {
    let source = AIUsageFakeSource(files: ["a": aiUsageFile(records: [aiUsageRecord("1")])])
    var cache = UsageScanCache()
    _ = try scan(source, &cache)
    let outcome = try scan(source, &cache)

    #expect(outcome.read == 0)
    #expect(outcome.unchanged == 1)
    #expect(source.reads == ["a"])
    #expect(cache.allRecords.count == 1)
  }

  @Test func aChangedSizeOrTimeReadsTheFileAgainAndReplacesItsRecords() throws {
    let source = AIUsageFakeSource(files: ["a": aiUsageFile(records: [aiUsageRecord("1")])])
    var cache = UsageScanCache()
    _ = try scan(source, &cache)

    source.set("a", aiUsageFile(size: 200, records: [aiUsageRecord("1"), aiUsageRecord("2")]))
    var outcome = try scan(source, &cache)
    #expect(outcome.read == 1)
    #expect(cache.allRecords.count == 2)

    source.set("a", aiUsageFile(size: 200, modified: 2_000, records: [aiUsageRecord("3")]))
    outcome = try scan(source, &cache)
    #expect(outcome.read == 1)
    #expect(cache.allRecords.map(\.id) == ["3"])
    #expect(source.reads == ["a", "a", "a"])
  }

  @Test func aDeletedFileIsDroppedWithItsRecords() throws {
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1")]),
      "b": aiUsageFile(records: [aiUsageRecord("2")]),
    ])
    var cache = UsageScanCache()
    _ = try scan(source, &cache)
    source.set("b", nil)
    let outcome = try scan(source, &cache)

    #expect(outcome.dropped == 1)
    #expect(cache.allRecords.map(\.id) == ["1"])
  }

  @Test func aNewFileIsReadAndTheOthersAreNot() throws {
    let source = AIUsageFakeSource(files: ["a": aiUsageFile(records: [aiUsageRecord("1")])])
    var cache = UsageScanCache()
    _ = try scan(source, &cache)
    source.set("b", aiUsageFile(records: [aiUsageRecord("2")]))
    let outcome = try scan(source, &cache)

    #expect(outcome.read == 1)
    #expect(outcome.unchanged == 1)
    #expect(source.reads == ["a", "b"])
  }

  @Test func aPassReadsAtMostTheCapAndLeavesTheRestPending() throws {
    var files: [String: AIUsageFakeSource.File] = [:]
    for index in 0..<7 {
      files["f\(index)"] = aiUsageFile(
        modified: Int64(index), records: [aiUsageRecord("r\(index)")])
    }
    let source = AIUsageFakeSource(files: files)
    var limits = UsageScanLimits.standard
    limits.maximumFilesPerCycle = 3
    var cache = UsageScanCache()

    var outcome = try scan(source, &cache, limits: limits)
    #expect(outcome.read == 3)
    #expect(outcome.pending == 4)
    // Newest first, so what the user just did shows up first.
    #expect(source.reads == ["f6", "f5", "f4"])

    outcome = try scan(source, &cache, limits: limits)
    #expect(outcome.read == 3)
    #expect(outcome.pending == 1)
    outcome = try scan(source, &cache, limits: limits)
    #expect(outcome.read == 1)
    #expect(outcome.pending == 0)
    #expect(cache.allRecords.count == 7)
  }

  @Test func aCancelledScanStopsBetweenFilesAndKeepsWhatItRead() throws {
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(modified: 2, records: [aiUsageRecord("1")]),
      "b": aiUsageFile(modified: 1, records: [aiUsageRecord("2")]),
    ])
    var cache = UsageScanCache()
    var calls = 0
    var failures: [String: UsageFileFingerprint] = [:]
    let outcome = try UsageScanner.scan(
      source, cache: &cache, limits: .standard, failures: &failures,
      isCancelled: {
        calls += 1
        return calls > 1
      })
    #expect(outcome.read == 1)
    #expect(outcome.pending == 1)
    #expect(cache.allRecords.count == 1)
  }

  @Test func aFileThatFailsKeepsItsOldRecordsAndIsNotRetriedWithinTheScan() throws {
    let source = AIUsageFakeSource(files: ["a": aiUsageFile(records: [aiUsageRecord("1")])])
    var cache = UsageScanCache()
    var failures: [String: UsageFileFingerprint] = [:]
    _ = try scan(source, &cache, failures: &failures)

    var broken = aiUsageFile(size: 999, records: [])
    broken.fails = true
    source.set("a", broken)
    var outcome = try scan(source, &cache, failures: &failures)
    #expect(outcome.failed == 1)
    #expect(outcome.pending == 0)
    #expect(cache.allRecords.map(\.id) == ["1"])
    #expect(source.reads.count == 2)

    // The next pass of the same scan leaves it alone, and still reports it as failing.
    outcome = try scan(source, &cache, failures: &failures)
    #expect(outcome.failed == 1)
    #expect(outcome.pending == 0)
    #expect(source.reads.count == 2)

    // A new scan, with the memory cleared, tries it again.
    failures = [:]
    outcome = try scan(source, &cache, failures: &failures)
    #expect(outcome.failed == 1)
    #expect(source.reads.count == 3)
  }

  @Test func aFileThatChangedAfterFailingIsTriedAgain() throws {
    let source = AIUsageFakeSource(files: ["a": aiUsageFile(records: [])])
    var cache = UsageScanCache()
    var failures: [String: UsageFileFingerprint] = [:]
    var broken = aiUsageFile(size: 5, records: [])
    broken.fails = true
    source.set("a", broken)
    _ = try scan(source, &cache, failures: &failures)

    source.set("a", aiUsageFile(size: 6, records: [aiUsageRecord("fixed")]))
    let outcome = try scan(source, &cache, failures: &failures)
    #expect(outcome.read == 1)
    #expect(outcome.failed == 0)
    #expect(failures.isEmpty)
    #expect(cache.allRecords.map(\.id) == ["fixed"])
  }

  @Test func manyBrokenFilesDoNotStarveTheHealthyOnes() throws {
    var files: [String: AIUsageFakeSource.File] = [:]
    for index in 0..<8 {
      var broken = aiUsageFile(modified: Int64(100 + index), records: [])
      broken.fails = true
      files["broken\(index)"] = broken
    }
    files["healthy"] = aiUsageFile(modified: 1, records: [aiUsageRecord("ok")])
    var limits = UsageScanLimits.standard
    limits.maximumFilesPerCycle = 3
    let source = AIUsageFakeSource(files: files)
    var cache = UsageScanCache()
    var failures: [String: UsageFileFingerprint] = [:]

    var passes = 0
    var outcome = UsageScanOutcome()
    repeat {
      outcome = try scan(source, &cache, limits: limits, failures: &failures)
      passes += 1
    } while outcome.pending > 0 && passes < 20

    #expect(passes < 20)
    #expect(outcome.pending == 0)
    #expect(outcome.failed == 8)
    #expect(cache.allRecords.map(\.id) == ["ok"])
    #expect(source.reads.count == 9)  // every file was tried once
  }

  @Test func skippedRecordsAreCountedAndKept() throws {
    let source = AIUsageFakeSource(files: ["a": aiUsageFile(records: [], skipped: 3)])
    var cache = UsageScanCache()
    let outcome = try scan(source, &cache)
    #expect(outcome.skippedRecords == 3)
    #expect(cache.skippedRecords == 3)
  }

  @Test func aSourceThatIsNotInstalledThrows() {
    let source = AIUsageFakeSource()
    source.setError(.notInstalled)
    var cache = UsageScanCache()
    #expect(throws: UsageSourceError.notInstalled) { try scan(source, &cache) }
  }

  @Test func theFileCapLimitsWhatIsConsidered() throws {
    var files: [String: AIUsageFakeSource.File] = [:]
    for index in 0..<10 { files["f\(index)"] = aiUsageFile(records: []) }
    var limits = UsageScanLimits.standard
    limits.maximumFiles = 4
    var cache = UsageScanCache()
    let outcome = try scan(AIUsageFakeSource(files: files), &cache, limits: limits)
    #expect(outcome.read == 4)
  }

  // MARK: Storage

  @Test func theRecordsComeInTheSameOrderWhateverTheDictionaryOrder() throws {
    var files: [String: AIUsageFakeSource.File] = [:]
    for index in 0..<12 {
      files["f\(index)"] = aiUsageFile(records: [aiUsageRecord("r\(index)")])
    }
    var first = UsageScanCache()
    var second = UsageScanCache()
    _ = try scan(AIUsageFakeSource(files: files), &first)
    _ = try scan(
      AIUsageFakeSource(
        files: Dictionary(uniqueKeysWithValues: files.reversed().map { ($0.key, $0.value) })),
      &second)
    #expect(first.allRecords == second.allRecords)
    #expect(first.allRecords == first.allRecords)
  }

  @Test func filesRankedByAFutureTimeAreRankedAsIfItWereAboutNow() throws {
    var cache = UsageScanCache()
    let source = AIUsageFakeSource(files: [
      "far": aiUsageFile(records: [
        aiUsageRecord("far", at: aiUsageNow.addingTimeInterval(3_000 * 86_400))
      ]),
      "soon": aiUsageFile(records: [
        aiUsageRecord("soon", at: aiUsageNow.addingTimeInterval(5 * 86_400))
      ]),
      "past": aiUsageFile(records: [
        aiUsageRecord("past", at: aiUsageNow.addingTimeInterval(-86_400))
      ]),
    ])
    _ = try scan(source, &cache)
    UsageScanner.enforceRecordLimit(&cache, limit: 1, now: aiUsageNow)

    // Both future files count as "a day from now", so they tie and the hash decides between
    // them: the year 2090 does not win by itself. The past file is dropped first.
    let survivor = try #require(cache.allRecords.first).id
    let expected = UsageHash.hex("far") > UsageHash.hex("soon") ? "far" : "soon"
    #expect(cache.allRecords.count == 1)
    #expect(survivor == expected)
  }

  @Test func theCacheKeepsNoFileKeyAndNoConversationText() throws {
    let source = AIUsageFakeSource(files: [
      "conversation-0123456789": aiUsageFile(records: [aiUsageRecord("1")])
    ])
    var cache = UsageScanCache()
    _ = try scan(source, &cache)
    let text = String(decoding: try #require(cache.encoded()), as: UTF8.self)

    #expect(!text.contains("conversation-0123456789"))
    #expect(text.contains(UsageHash.hex("conversation-0123456789")))
  }

  @Test func theCacheRoundTrips() throws {
    var cache = UsageScanCache()
    _ = try scan(
      AIUsageFakeSource(files: ["a": aiUsageFile(records: [aiUsageRecord("1", uncached: 4)])]),
      &cache)
    let decoded = UsageScanCache.decode(try #require(cache.encoded()))
    #expect(decoded == cache)
  }

  @Test func aDamagedOrForeignCacheIsEmpty() {
    #expect(UsageScanCache.decode(Data("not json".utf8)) == UsageScanCache())
    #expect(UsageScanCache.decode(Data("{\"version\":99,\"files\":{}}".utf8)) == UsageScanCache())
    #expect(UsageScanCache.decode(Data()) == UsageScanCache())
  }

  @Test func theRecordLimitDropsTheOldestFilesRecordsButKeepsTheirFingerprints() throws {
    var cache = UsageScanCache()
    let source = AIUsageFakeSource(files: [
      "old": aiUsageFile(
        records: [
          aiUsageRecord("o1", at: aiUsageNow.addingTimeInterval(-86_400)),
          aiUsageRecord("o2", at: aiUsageNow.addingTimeInterval(-86_400)),
        ]),
      "new": aiUsageFile(records: [aiUsageRecord("n1"), aiUsageRecord("n2")]),
    ])
    _ = try scan(source, &cache)
    UsageScanner.enforceRecordLimit(&cache, limit: 3, now: aiUsageNow)

    #expect(Set(cache.allRecords.map(\.id)) == ["n1", "n2"])
    let outcome = try scan(source, &cache)  // the emptied file is not read again
    #expect(outcome.read == 0)
    #expect(outcome.unchanged == 2)
  }

  @Test func retainRecordsFiltersWithoutForgettingFiles() throws {
    var cache = UsageScanCache()
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [
        aiUsageRecord("keep"), aiUsageRecord("drop", at: aiUsageNow.addingTimeInterval(-9_999_999)),
      ])
    ])
    _ = try scan(source, &cache)
    let cutoff = aiUsageNow.addingTimeInterval(-86_400)
    cache.retainRecords { $0.date >= cutoff }
    #expect(cache.allRecords.map(\.id) == ["keep"])
    #expect(try scan(source, &cache).unchanged == 1)
  }
}
