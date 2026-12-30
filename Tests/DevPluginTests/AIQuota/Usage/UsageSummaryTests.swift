import Foundation
import Testing

@testable import PluginAIQuota

@Suite("UsageSummary")
struct UsageSummaryTests {
  private func summary(
    _ records: [UsageRecord], period: UsagePeriod, sources: Set<UsageSourceID>? = nil,
    zone: String = "UTC", now: Date = aiUsageNow
  ) -> UsageSummary {
    let aggregator = UsageAggregator(
      calendar: aiUsageCalendar(zone), retentionDays: 365,
      resolver: ModelPriceResolver(table: aiUsageTable()))
    return UsageSummary.make(
      aggregator.aggregate(records, now: now), period: period, sources: sources, now: now,
      calendar: aiUsageCalendar(zone))
  }

  private func ago(_ days: Int) -> Date { aiUsageNow.addingTimeInterval(Double(-days) * 86_400) }

  @Test func theChartHasOnePointPerDayEvenWithoutUsage() {
    let result = summary([aiUsageRecord("a", uncached: 10)], period: .week)
    #expect(result.days.count == 7)
    #expect(result.days.last?.tokens == 10)
    #expect(result.days.dropLast().allSatisfy { $0.tokens == 0 })
    #expect(zip(result.days, result.days.dropFirst()).allSatisfy { $0.day < $1.day })
  }

  @Test func todayCoversTodayOnly() {
    let result = summary(
      [aiUsageRecord("a", uncached: 10), aiUsageRecord("b", at: ago(1), uncached: 99)],
      period: .today)
    #expect(result.days.count == 1)
    #expect(result.totals.totalTokens == 10)
  }

  @Test func eachPeriodIncludesItsOldestDayAndNotTheDayBefore() {
    for period in UsagePeriod.allCases where period != .today {
      let result = summary(
        [
          aiUsageRecord("in", at: ago(period.days - 1), uncached: 1),
          aiUsageRecord("out", at: ago(period.days), uncached: 100),
        ], period: period)
      #expect(result.totals.totalTokens == 1, "\(period)")
      #expect(result.days.count == period.days)
    }
  }

  @Test func theSourceFilterNarrowsTheTotals() {
    let records = [aiUsageRecord("a", uncached: 10)]
    #expect(summary(records, period: .week, sources: [.antigravity]).totals.totalTokens == 10)
    #expect(summary(records, period: .week, sources: []).isEmpty)
    #expect(summary(records, period: .week, sources: nil).totals.totalTokens == 10)
  }

  @Test func modelsAreSortedByCostThenTokensAndShareTheTokens() {
    let result = summary(
      [
        aiUsageRecord("a", model: "claude-sonnet-4-5", uncached: 1_000_000),
        aiUsageRecord("b", model: "claude-opus-4-5", uncached: 1_000_000),
        aiUsageRecord("c", model: "antigravity-m1", uncached: 2_000_000),
      ], period: .week)
    #expect(
      result.models.map(\.model) == ["claude-opus-4-5", "claude-sonnet-4-5", "antigravity-m1"])
    #expect(abs(result.models.map(\.share).reduce(0, +) - 1) < 1e-9)
    #expect(result.models[2].share == 0.5)
    #expect(result.models[2].isUnpriced)
    #expect(!result.models[0].isUnpriced)
  }

  @Test func aTotalWithAnUnpricedModelIsMarkedAsAMinimum() {
    let result = summary(
      [aiUsageRecord("a", uncached: 100), aiUsageRecord("b", model: "mystery", uncached: 100)],
      period: .week)
    #expect(result.hasUnpriced)
    #expect(result.days.last?.hasUnpriced == true)
    #expect(!result.totals.isFullyUnpriced)
  }

  @Test func daysAreComputedInTheGivenTimeZone() {
    // 23:30 UTC on the 23rd is the 24th in Auckland, which is "today" there at 01:00.
    let now = aiUsageDate(2026, 12, 24, 1, 0)
    let record = aiUsageRecord("a", at: aiUsageDate(2026, 12, 23, 23, 30), uncached: 5)
    #expect(
      summary([record], period: .today, zone: "Pacific/Auckland", now: now).totals.totalTokens == 5)
    #expect(summary([record], period: .today, zone: "UTC", now: now).isEmpty)
    let early = aiUsageRecord("b", at: aiUsageDate(2026, 12, 23, 22, 0), uncached: 7)
    #expect(summary([early], period: .today, zone: "UTC", now: now).isEmpty)
    #expect(
      summary([early], period: .today, zone: "Pacific/Auckland", now: now).totals.totalTokens == 7)
  }

  @Test func aWeekAcrossADSTChangeHasSevenDistinctDays() {
    let zone = "America/New_York"
    let now = aiUsageDate(2026, 3, 10, 12, zone: zone)
    let result = summary([], period: .week, zone: zone, now: now)
    #expect(result.days.count == 7)
    #expect(Set(result.days.map(\.day)).count == 7)
    #expect(result.days.first?.day == UsageDay(year: 2026, month: 3, day: 4))
    #expect(result.days.contains { $0.day == UsageDay(year: 2026, month: 3, day: 8) })
  }

  @Test func formatsNumbersForASmallScreen() {
    #expect(UsageFormat.tokens(0) == "0")
    #expect(UsageFormat.tokens(999) == "999")
    #expect(UsageFormat.tokens(1_000) == "1k")
    #expect(UsageFormat.tokens(1_234) == "1.2k")
    #expect(UsageFormat.tokens(12_345) == "12.3k")
    #expect(UsageFormat.tokens(123_456) == "123k")
    #expect(UsageFormat.tokens(999_400) == "999k")
    #expect(UsageFormat.tokens(999_600) == "1M")
    #expect(UsageFormat.tokens(999_400_000) == "999M")
    #expect(UsageFormat.tokens(999_600_000) == "1B")
    #expect(UsageFormat.tokens(3_400_000) == "3.4M")
    #expect(UsageFormat.tokens(5_600_000_000) == "5.6B")
    #expect(UsageFormat.tokens(-4) == "-4")
    #expect(UsageFormat.dollars(0) == "$0.00")
    #expect(UsageFormat.dollars(0.004) == "<$0.01")
    #expect(UsageFormat.dollars(12.345) == "$12.35")
    #expect(UsageFormat.dollars(.nan) == "$0.00")
  }
}
