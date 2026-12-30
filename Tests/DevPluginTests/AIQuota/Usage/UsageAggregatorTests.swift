import Foundation
import Testing

@testable import PluginAIQuota

@Suite("UsageAggregator")
struct UsageAggregatorTests {
  private func aggregator(
    _ zone: String = "UTC", retention: Int = 92, aliases: [String: String] = [:]
  ) -> UsageAggregator {
    UsageAggregator(
      calendar: aiUsageCalendar(zone), retentionDays: retention,
      resolver: ModelPriceResolver(table: aiUsageTable(), aliases: aliases))
  }

  // MARK: Sums

  @Test func sumsTokensCostAndSessionsPerDayAndModel() {
    let result = aggregator().aggregate(
      [
        aiUsageRecord("a", session: "s1", uncached: 1_000, cached: 2_000, output: 100),
        aiUsageRecord("b", session: "s2", uncached: 500, output: 50, reasoning: 10),
        aiUsageRecord("c", model: "gemini-2.5-pro", session: "s1", uncached: 100),
      ], now: aiUsageNow)

    #expect(result.buckets.count == 2)
    let key = UsageBucketKey(
      day: UsageDay(year: 2026, month: 12, day: 23), source: .antigravity,
      model: "claude-sonnet-4-5")
    let bucket = result.buckets[key]
    #expect(bucket?.uncachedInput == 1_500)
    #expect(bucket?.cachedInput == 2_000)
    #expect(bucket?.output == 150)
    #expect(bucket?.reasoning == 10)
    #expect(bucket?.records == 2)
    #expect(bucket?.sessions == 2)
    #expect(bucket?.totalTokens == 3_660)
    let expected = 1_500 * 3e-6 + 2_000 * 0.3e-6 + 160 * 15e-6
    #expect(abs((bucket?.costUsd ?? 0) - expected) < 1e-12)
    #expect(abs((bucket?.categoryCost.total ?? 0) - expected) < 1e-12)
    #expect(abs((bucket?.cacheSavingsUsd ?? 0) - 2_000 * 2.7e-6) < 1e-12)
  }

  @Test func theSameModelUnderTwoSpellingsIsOneBucket() {
    let result = aggregator().aggregate(
      [
        aiUsageRecord("a", model: "claude-sonnet-4-5-20250929", uncached: 1),
        aiUsageRecord("b", model: "anthropic/claude-sonnet-4-5", uncached: 1),
      ], now: aiUsageNow)
    #expect(result.buckets.count == 1)
    #expect(result.buckets.values.first?.records == 2)
  }

  @Test func aModelWithoutAPriceIsCountedAsUnpricedNotFree() {
    let result = aggregator().aggregate(
      [
        aiUsageRecord("a", model: "antigravity-m556", uncached: 1_000, output: 200),
        aiUsageRecord("b", model: "claude-sonnet-4-5", uncached: 1_000),
      ], now: aiUsageNow)
    let unknown = result.buckets.first { $0.key.model == "antigravity-m556" }?.value
    #expect(unknown?.costUsd == 0)
    #expect(unknown?.unpricedRecords == 1)
    #expect(unknown?.unpricedTokens == 1_200)
    #expect(unknown?.isFullyUnpriced == true)
    let known = result.buckets.first { $0.key.model == "claude-sonnet-4-5" }?.value
    #expect(known?.hasUnpriced == false)
  }

  @Test func anAliasPricesAnotherwiseUnknownModel() {
    let result = aggregator(aliases: ["antigravity-m556": "gemini-2.5-pro"]).aggregate(
      [aiUsageRecord("a", model: "antigravity-m556", uncached: 1_000)], now: aiUsageNow)
    let bucket = result.buckets.values.first
    #expect(bucket?.unpricedRecords == 0)
    #expect(abs((bucket?.costUsd ?? 0) - 1_000 * 1.25e-6) < 1e-12)
  }

  // MARK: Dedupe

  @Test func theSameRecordIdCountsOnce() {
    let result = aggregator().aggregate(
      [
        aiUsageRecord("same", uncached: 10), aiUsageRecord("same", uncached: 10),
        aiUsageRecord("other", uncached: 5),
      ],
      now: aiUsageNow)
    #expect(result.duplicateRecords == 1)
    #expect(result.buckets.values.reduce(0) { $0 + $1.uncachedInput } == 15)
  }

  // MARK: Days

  @Test func aDayFollowsTheCurrentTimeZoneNotUTC() {
    // 2026-12-23 23:30 UTC is already the 24th in Auckland (UTC+13) and still the 23rd in UTC.
    let record = aiUsageRecord("a", at: aiUsageDate(2026, 12, 23, 23, 30), uncached: 1)
    let now = aiUsageDate(2026, 12, 24, 1, 0)

    let utc = aggregator("UTC").aggregate([record], now: now)
    #expect(utc.buckets.keys.first?.day == UsageDay(year: 2026, month: 12, day: 23))
    let auckland = aggregator("Pacific/Auckland").aggregate([record], now: now)
    #expect(auckland.buckets.keys.first?.day == UsageDay(year: 2026, month: 12, day: 24))
  }

  @Test func theLastAndFirstSecondOfALocalDayLandInTheRightBuckets() {
    let calendar = aiUsageCalendar("America/Los_Angeles")
    let start = calendar.startOfDay(for: aiUsageDate(2026, 12, 23, 12, zone: "America/Los_Angeles"))
    let records = [
      aiUsageRecord("before", at: start.addingTimeInterval(-1), uncached: 1),
      aiUsageRecord("first", at: start, uncached: 2),
      aiUsageRecord("last", at: start.addingTimeInterval(86_399), uncached: 4),
      aiUsageRecord("next", at: start.addingTimeInterval(86_400), uncached: 8),
    ]
    let result = aggregator("America/Los_Angeles").aggregate(
      records, now: start.addingTimeInterval(90_000))
    let byDay = Dictionary(
      uniqueKeysWithValues: result.buckets.map { ($0.key.day.description, $0.value.uncachedInput) })
    #expect(byDay == ["2026-12-22": 1, "2026-12-23": 6, "2026-12-24": 8])
  }

  @Test func aSpringForwardDayOf23HoursIsOneBucket() {
    let zone = "America/New_York"  // 2026-03-08 has 23 hours
    let now = aiUsageDate(2026, 3, 9, 12, zone: zone)
    let records = [
      aiUsageRecord("a", at: aiUsageDate(2026, 3, 8, 0, 30, zone: zone), uncached: 1),
      aiUsageRecord("b", at: aiUsageDate(2026, 3, 8, 3, 30, zone: zone), uncached: 2),
      aiUsageRecord("c", at: aiUsageDate(2026, 3, 8, 23, 30, zone: zone), uncached: 4),
      aiUsageRecord("d", at: aiUsageDate(2026, 3, 9, 0, 30, zone: zone), uncached: 8),
    ]
    let result = aggregator(zone).aggregate(records, now: now)
    let byDay = Dictionary(
      uniqueKeysWithValues: result.buckets.map { ($0.key.day.description, $0.value.uncachedInput) })
    #expect(byDay == ["2026-03-08": 7, "2026-03-09": 8])
  }

  @Test func aFallBackDayOf25HoursIsOneBucket() {
    let zone = "America/New_York"  // 2026-11-01 has 25 hours
    let now = aiUsageDate(2026, 11, 2, 12, zone: zone)
    let calendar = aiUsageCalendar(zone)
    let start = calendar.startOfDay(for: aiUsageDate(2026, 11, 1, 12, zone: zone))
    let records = [
      aiUsageRecord("a", at: start.addingTimeInterval(30 * 60), uncached: 1),
      // 23:30 local, the last half hour of a 25-hour day.
      aiUsageRecord("b", at: start.addingTimeInterval(24 * 3_600 + 30 * 60), uncached: 2),
      // 00:30 the next day.
      aiUsageRecord("c", at: start.addingTimeInterval(25 * 3_600 + 30 * 60), uncached: 4),
    ]
    let result = aggregator(zone).aggregate(records, now: now)
    let byDay = Dictionary(
      uniqueKeysWithValues: result.buckets.map { ($0.key.day.description, $0.value.uncachedInput) })
    #expect(byDay == ["2026-11-01": 3, "2026-11-02": 4])
  }

  // MARK: Retention

  @Test func retentionKeepsTheLastNDaysTodayIncluded() {
    let aggregator = aggregator(retention: 7)
    let day = { (offset: Int) in aiUsageNow.addingTimeInterval(Double(offset) * 86_400) }
    let result = aggregator.aggregate(
      [
        aiUsageRecord("today", at: day(0), uncached: 1),
        aiUsageRecord("sixAgo", at: day(-6), uncached: 1),
        aiUsageRecord("sevenAgo", at: day(-7), uncached: 1),
        aiUsageRecord("old", at: day(-90), uncached: 1),
      ], now: aiUsageNow)
    #expect(result.buckets.count == 2)
    #expect(result.prunedRecords == 2)
    #expect(aggregator.oldestKeptDay(now: aiUsageNow) == UsageDay(year: 2026, month: 12, day: 17))
  }

  @Test func theRetentionBoundaryFollowsTheTimeZone() {
    // 7 days at 12:00 UTC on the 23rd keeps the 17th. At 00:30 on the 17th in Auckland it is
    // still the 16th in UTC, so a UTC calendar would prune it and an Auckland one must not.
    let record = aiUsageRecord(
      "edge", at: aiUsageDate(2026, 12, 17, 0, 30, zone: "Pacific/Auckland"), uncached: 1)
    let now = aiUsageDate(2026, 12, 23, 20, 0, zone: "Pacific/Auckland")
    #expect(
      aggregator("Pacific/Auckland", retention: 7).aggregate([record], now: now).buckets.count == 1)
    #expect(aggregator("UTC", retention: 7).aggregate([record], now: now).buckets.isEmpty)
  }

  @Test func aRecordFromTheFutureIsNotCounted() {
    let result = aggregator().aggregate(
      [
        aiUsageRecord("soon", at: aiUsageNow.addingTimeInterval(3_600), uncached: 1),
        aiUsageRecord("wrong", at: aiUsageNow.addingTimeInterval(10 * 86_400), uncached: 1),
      ], now: aiUsageNow)
    #expect(result.buckets.values.reduce(0) { $0 + $1.records } == 1)
    #expect(result.prunedRecords == 1)
  }

  @Test func retentionBelowOneDayIsRaisedToOne() {
    let aggregator = aggregator(retention: 0)
    #expect(aggregator.retentionDays == 1)
    let result = aggregator.aggregate(
      [
        aiUsageRecord("a", uncached: 1),
        aiUsageRecord("b", at: aiUsageNow.addingTimeInterval(-86_400), uncached: 1),
      ],
      now: aiUsageNow)
    #expect(result.buckets.count == 1)
  }

  @Test func retainedDropsOnlyOldRecords() {
    let kept = aggregator(retention: 7).retained(
      [aiUsageRecord("a"), aiUsageRecord("b", at: aiUsageNow.addingTimeInterval(-30 * 86_400))],
      now: aiUsageNow)
    #expect(kept.map(\.id) == ["a"])
  }

  // MARK: Types

  @Test func aDayPrintsAsISOAndOrders() {
    #expect(UsageDay(year: 2026, month: 3, day: 8).description == "2026-03-08")
    #expect(UsageDay(year: 2026, month: 12, day: 1) > UsageDay(year: 2026, month: 3, day: 31))
  }

  @Test func theHashIsStableAndHidesTheInput() {
    #expect(UsageHash.hex("abc") == UsageHash.hex("abc"))
    #expect(UsageHash.hex("abc") != UsageHash.hex("abd"))
    #expect(UsageHash.hex("").count == 16)
    #expect(!UsageHash.hex("conversation-id").contains("conversation"))
  }

  @Test func aRecordFromADamagedCacheCannotOverflowASum() throws {
    let json = """
      {"id":"a","src":"antigravity","m":"x","t":9223372036854775807,"s":"s",
      "u":9223372036854775807,"c":9223372036854775807,"w":9223372036854775807,
      "w1":9223372036854775807,"o":9223372036854775807,"r":-5}
      """
    let record = try JSONDecoder().decode(UsageRecord.self, from: Data(json.utf8))

    #expect(record.uncachedInput == UsageRecord.maximumCounter)
    #expect(record.cacheCreation1h == UsageRecord.maximumCounter)
    #expect(record.reasoning == 0)
    #expect(record.timestamp == UsageRecord.maximumTimestamp)
    #expect(record.totalTokens == 4 * UsageRecord.maximumCounter)
    // Such a record is far in the future, so it is pruned rather than counted.
    #expect(aggregator().aggregate([record], now: aiUsageNow).buckets.isEmpty)
  }

  @Test func aRecordRoundTripsThroughJSONWithoutZeroCounters() throws {
    let record = aiUsageRecord("a", uncached: 5, output: 7)
    let data = try JSONEncoder().encode(record)
    let text = String(decoding: data, as: UTF8.self)
    #expect(try JSONDecoder().decode(UsageRecord.self, from: data) == record)
    #expect(!text.contains("\"w\""))
    #expect(!text.contains("\"r\""))
  }
}
