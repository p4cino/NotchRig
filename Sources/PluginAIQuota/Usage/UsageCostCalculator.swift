import Foundation

/// What one record cost.
struct UsageCost: Equatable, Sendable {
  var categories = UsageCategoryCost()
  /// What the cache saved: cached tokens at the input price, minus what they cost.
  var cacheSavings = 0.0

  var total: Double { categories.total }
}

/// Prices a record. Pure arithmetic, so the rules are testable without any table.
enum UsageCostCalculator {
  /// The rates that apply to one record, after the long-context tier is chosen.
  private struct Rates {
    var input: Double
    var output: Double
    var cacheRead: Double
    var cacheWrite: Double
    var cacheWrite1h: Double
  }

  /// - Reasoning tokens bill as output.
  /// - Cached tokens cost the cache-read price, or the input price when the provider has none.
  /// - Cache writes cost the five-minute price, except the part the record marks as one-hour.
  /// - A prompt above the model's long-context threshold prices the whole record at the tier.
  ///   The table has no one-hour price for a tier, so the tier's write price is used for both.
  static func cost(of record: UsageRecord, price: ModelPrice) -> UsageCost {
    let rates = rates(for: record, price: price)
    let oneHour = record.cacheCreation1h
    let fiveMinutes = record.cacheCreation - oneHour
    let categories = UsageCategoryCost(
      input: Double(record.uncachedInput) * rates.input,
      cacheRead: Double(record.cachedInput) * rates.cacheRead,
      cacheWrite: Double(fiveMinutes) * rates.cacheWrite + Double(oneHour) * rates.cacheWrite1h,
      output: Double(record.output + record.reasoning) * rates.output)
    return UsageCost(
      categories: categories,
      cacheSavings: Double(record.cachedInput) * max(rates.input - rates.cacheRead, 0))
  }

  private static func rates(for record: UsageRecord, price: ModelPrice) -> Rates {
    if let tier = price.longContext, record.promptTokens > tier.threshold {
      let write = tier.cacheWrite ?? price.cacheWrite ?? tier.input
      return Rates(
        input: tier.input, output: tier.output,
        cacheRead: tier.cacheRead ?? price.cacheRead ?? tier.input,
        cacheWrite: write, cacheWrite1h: write)
    }
    let write = price.cacheWrite ?? price.input
    return Rates(
      input: price.input, output: price.output, cacheRead: price.cacheRead ?? price.input,
      cacheWrite: write, cacheWrite1h: price.cacheWrite1h ?? write)
  }
}
