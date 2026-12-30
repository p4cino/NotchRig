import Foundation

/// The buckets built from a set of records, and what was left out on the way.
struct UsageAggregation: Equatable, Sendable {
  var buckets: [UsageBucketKey: UsageBucket] = [:]
  /// Records that repeated an id already counted.
  var duplicateRecords = 0
  /// Records older than the retention, or dated in the future.
  var prunedRecords = 0
}

/// Sums records into day x source x model buckets.
///
/// Days are computed with the calendar it is given, so they follow the user's time zone and its
/// daylight saving changes. Prices are applied here, not stored: changing an alias or refreshing the
/// table reprices everything without reading a file again.
struct UsageAggregator: Sendable {
  /// A record dated further ahead than this is a wrong clock, not usage.
  static let futureTolerance: TimeInterval = 86_400

  let calendar: Calendar
  let retentionDays: Int
  let resolver: ModelPriceResolver

  init(calendar: Calendar, retentionDays: Int, resolver: ModelPriceResolver) {
    self.calendar = calendar
    self.retentionDays = max(retentionDays, 1)
    self.resolver = resolver
  }

  /// The first day that is still kept at `now`: `retentionDays` days, today included.
  func oldestKeptDay(now: Date) -> UsageDay {
    let today = calendar.startOfDay(for: now)
    let first = calendar.date(byAdding: .day, value: -(retentionDays - 1), to: today) ?? today
    return UsageDay(first, calendar: calendar)
  }

  func aggregate(_ records: some Sequence<UsageRecord>, now: Date) -> UsageAggregation {
    var result = UsageAggregation()
    var seen: Set<String> = []
    let oldest = oldestKeptDay(now: now)
    let latest = now.addingTimeInterval(Self.futureTolerance)
    // One lookup per model name, not per record.
    var prices: [String: ModelPrice?] = [:]
    for record in records {
      guard seen.insert("\(record.source.rawValue):\(record.id)").inserted else {
        result.duplicateRecords += 1
        continue
      }
      let date = record.date
      let day = UsageDay(date, calendar: calendar)
      guard day >= oldest, date <= latest else {
        result.prunedRecords += 1
        continue
      }
      let key = UsageBucketKey(
        day: day, source: record.source, model: ModelNameNormalizer.displayName(record.model))
      var bucket = result.buckets[key] ?? UsageBucket()
      bucket.uncachedInput += record.uncachedInput
      bucket.cachedInput += record.cachedInput
      bucket.cacheCreation += record.cacheCreation
      bucket.output += record.output
      bucket.reasoning += record.reasoning
      bucket.records += 1
      bucket.sessionIDs.insert(record.session)
      let price: ModelPrice?
      if let known = prices[record.model] {
        price = known
      } else {
        price = resolver.price(for: record.model)
        prices[record.model] = .some(price)
      }
      if let price {
        let cost = UsageCostCalculator.cost(of: record, price: price)
        bucket.costUsd += cost.total
        bucket.cacheSavingsUsd += cost.cacheSavings
        bucket.categoryCost += cost.categories
      } else {
        bucket.unpricedRecords += 1
        bucket.unpricedTokens += record.totalTokens
      }
      result.buckets[key] = bucket
    }
    return result
  }

  /// The records that are inside the retention, for storing. Older ones are dropped for good.
  func retained(_ records: [UsageRecord], now: Date) -> [UsageRecord] {
    let oldest = oldestKeptDay(now: now)
    return records.filter { UsageDay($0.date, calendar: calendar) >= oldest }
  }
}
