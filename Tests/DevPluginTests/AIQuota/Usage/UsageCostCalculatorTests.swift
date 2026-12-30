import Foundation
import Testing

@testable import PluginAIQuota

@Suite("UsageCostCalculator")
struct UsageCostCalculatorTests {
  private let price = ModelPrice(
    input: 3e-6, output: 15e-6, cacheRead: 0.3e-6, cacheWrite: 3.75e-6, cacheWrite1h: 6e-6)

  private func cost(_ record: UsageRecord, _ price: ModelPrice? = nil) -> UsageCost {
    UsageCostCalculator.cost(of: record, price: price ?? self.price)
  }

  @Test func plainInputAndOutput() {
    let result = cost(aiUsageRecord(uncached: 1_000, output: 100))
    #expect(abs(result.categories.input - 0.003) < 1e-12)
    #expect(abs(result.categories.output - 0.0015) < 1e-12)
    #expect(abs(result.total - 0.0045) < 1e-12)
  }

  @Test func cachedTokensCostTheCacheReadPriceAndSaveTheDifference() {
    let result = cost(aiUsageRecord(cached: 10_000))
    #expect(abs(result.categories.cacheRead - 0.003) < 1e-12)
    #expect(abs(result.cacheSavings - 10_000 * (3e-6 - 0.3e-6)) < 1e-12)
  }

  @Test func withoutACachePriceCachedTokensCostTheInputPriceAndSaveNothing() {
    let result = cost(aiUsageRecord(cached: 1_000), ModelPrice(input: 2e-6, output: 4e-6))
    #expect(abs(result.categories.cacheRead - 0.002) < 1e-12)
    #expect(result.cacheSavings == 0)
  }

  @Test func cacheWritesUseTheFiveMinuteAndTheOneHourPrice() {
    let result = cost(aiUsageRecord(written: 1_000, writtenHour: 400))
    #expect(abs(result.categories.cacheWrite - (600 * 3.75e-6 + 400 * 6e-6)) < 1e-12)
  }

  @Test func theOneHourPartCannotExceedTheWrittenTokens() {
    let record = aiUsageRecord(written: 100, writtenHour: 500)
    #expect(record.cacheCreation1h == 100)
  }

  @Test func withoutAWritePriceWritesCostTheInputPrice() {
    let result = cost(aiUsageRecord(written: 1_000), ModelPrice(input: 2e-6, output: 4e-6))
    #expect(abs(result.categories.cacheWrite - 0.002) < 1e-12)
  }

  @Test func withoutAOneHourPriceTheFiveMinutePriceApplies() {
    let result = cost(
      aiUsageRecord(written: 1_000, writtenHour: 1_000),
      ModelPrice(input: 2e-6, output: 4e-6, cacheWrite: 2.5e-6))
    #expect(abs(result.categories.cacheWrite - 0.0025) < 1e-12)
  }

  @Test func reasoningTokensBillAsOutput() {
    let result = cost(aiUsageRecord(output: 100, reasoning: 400))
    #expect(abs(result.categories.output - 500 * 15e-6) < 1e-12)
  }

  private let tiered = ModelPrice(
    input: 1.25e-6, output: 10e-6, cacheRead: 0.125e-6,
    longContext: .init(
      threshold: 200_000, input: 2.5e-6, output: 15e-6, cacheRead: 0.25e-6, cacheWrite: nil))

  @Test func aPromptAtTheThresholdIsNotLongContext() {
    let result = cost(aiUsageRecord(uncached: 100_000, cached: 100_000, output: 1_000), tiered)
    #expect(abs(result.categories.input - 100_000 * 1.25e-6) < 1e-9)
    #expect(abs(result.categories.output - 1_000 * 10e-6) < 1e-9)
  }

  @Test func aPromptAboveTheThresholdPricesTheWholeRecordAtTheTier() {
    let result = cost(aiUsageRecord(uncached: 100_001, cached: 100_000, output: 1_000), tiered)
    #expect(abs(result.categories.input - 100_001 * 2.5e-6) < 1e-9)
    #expect(abs(result.categories.cacheRead - 100_000 * 0.25e-6) < 1e-9)
    #expect(abs(result.categories.output - 1_000 * 15e-6) < 1e-9)
    #expect(abs(result.cacheSavings - 100_000 * (2.5e-6 - 0.25e-6)) < 1e-9)
  }

  @Test func theLongContextTierCountsCachedAndWrittenTokensInThePrompt() {
    let record = aiUsageRecord(uncached: 10, cached: 150_000, written: 60_000)
    #expect(record.promptTokens == 210_010)
    #expect(cost(record, tiered).categories.input == 10 * 2.5e-6)
  }

  @Test func aTierWithoutACacheReadPriceFallsBackToTheBaseOne() {
    let price = ModelPrice(
      input: 1e-6, output: 2e-6, cacheRead: 0.1e-6,
      longContext: .init(threshold: 10, input: 3e-6, output: 4e-6, cacheRead: nil, cacheWrite: nil))
    let result = cost(aiUsageRecord(uncached: 10, cached: 5), price)
    #expect(abs(result.categories.cacheRead - 5 * 0.1e-6) < 1e-15)
  }

  @Test func anEmptyRecordCostsNothing() {
    #expect(cost(aiUsageRecord()).total == 0)
  }

  @Test func negativeCountersAreClampedWhenARecordIsMade() {
    let record = aiUsageRecord(uncached: -5, cached: -1, output: -9)
    #expect(record.totalTokens == 0)
  }
}
