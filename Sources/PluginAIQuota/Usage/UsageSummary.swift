import Foundation

enum UsagePeriod: String, CaseIterable, Identifiable, Sendable {
  case today
  case week
  case month
  case quarter

  var id: Self { self }

  /// Days the period spans, today included.
  var days: Int {
    switch self {
    case .today: 1
    case .week: 7
    case .month: 30
    case .quarter: 92
    }
  }

  var title: String {
    switch self {
    case .today: L10n.string("Today")
    case .week: L10n.string("7 d")
    case .month: L10n.string("30 d")
    case .quarter: L10n.string("92 d")
    }
  }
}

/// What one day of the chart shows.
struct UsageDayPoint: Equatable, Identifiable, Sendable {
  let day: UsageDay
  let date: Date
  var tokens = 0
  var costUsd = 0.0
  /// Some of the day's usage has no price, so `costUsd` is a lower bound.
  var hasUnpriced = false

  var id: UsageDay { day }
}

/// One row of the per-model table.
struct UsageModelRow: Equatable, Identifiable, Sendable {
  let model: String
  let source: UsageSourceID
  var bucket: UsageBucket
  /// Share of all tokens of the period, 0 to 1.
  var share = 0.0

  var id: String { source.rawValue + ":" + model }
  /// Every record of this model lacks a price. The cost is unknown, not zero.
  var isUnpriced: Bool { bucket.isFullyUnpriced }
}

/// The statistics of one period and source filter, ready to draw.
struct UsageSummary: Equatable, Sendable {
  var totals = UsageBucket()
  var days: [UsageDayPoint] = []
  var models: [UsageModelRow] = []

  var isEmpty: Bool { totals.records == 0 }
  /// At least one record of the period had no price: the total cost is a lower bound.
  var hasUnpriced: Bool { totals.hasUnpriced }

  /// - Parameters:
  ///   - sources: the sources to include; `nil` is all.
  ///   - now: decides what "today" is, in `calendar`'s time zone.
  static func make(
    _ aggregation: UsageAggregation, period: UsagePeriod, sources: Set<UsageSourceID>? = nil,
    now: Date, calendar: Calendar
  ) -> Self {
    let today = calendar.startOfDay(for: now)
    let firstStart = calendar.date(byAdding: .day, value: -(period.days - 1), to: today) ?? today
    let first = UsageDay(firstStart, calendar: calendar)

    // The days are stepped through the calendar, not by 86 400 seconds, so a day of 23 or 25 hours
    // is still one day.
    var points: [UsageDay: UsageDayPoint] = [:]
    var order: [UsageDay] = []
    for offset in 0..<period.days {
      guard let date = calendar.date(byAdding: .day, value: offset, to: firstStart) else {
        continue
      }
      let day = UsageDay(date, calendar: calendar)
      if points[day] == nil {
        points[day] = UsageDayPoint(day: day, date: date)
        order.append(day)
      }
    }

    var summary = Self()
    var byModel: [String: UsageModelRow] = [:]
    for (key, bucket) in aggregation.buckets where key.day >= first {
      guard sources?.contains(key.source) ?? true, points[key.day] != nil else { continue }
      summary.totals.merge(bucket)
      points[key.day]?.tokens += bucket.totalTokens
      points[key.day]?.costUsd += bucket.costUsd
      if bucket.hasUnpriced { points[key.day]?.hasUnpriced = true }
      let rowID = key.source.rawValue + ":" + key.model
      var row =
        byModel[rowID] ?? UsageModelRow(model: key.model, source: key.source, bucket: .init())
      row.bucket.merge(bucket)
      byModel[rowID] = row
    }
    summary.days = order.compactMap { points[$0] }
    let total = Double(summary.totals.totalTokens)
    summary.models = byModel.values
      .map { row in
        var row = row
        row.share = total > 0 ? Double(row.bucket.totalTokens) / total : 0
        return row
      }
      .sorted {
        // Priced models by cost, then the rest by tokens, so the table has a stable order.
        ($0.bucket.costUsd, $0.bucket.totalTokens, $1.model)
          > ($1.bucket.costUsd, $1.bucket.totalTokens, $0.model)
      }
    return summary
  }
}

/// Short numbers for a small screen.
enum UsageFormat {
  /// `1.2k`, `3.4M`, `5.6B`.
  static func tokens(_ value: Int) -> String {
    let number = Double(max(value, 0))
    let units: [(size: Double, suffix: String)] = [(1e3, "k"), (1e6, "M"), (1e9, "B")]
    guard var index = units.lastIndex(where: { number >= $0.size }) else { return String(value) }
    var text = compact(number / units[index].size)
    // A value that rounds to "1000k" is "1M".
    while (Double(text) ?? 0) >= 1_000, index + 1 < units.count {
      index += 1
      text = compact(number / units[index].size)
    }
    return text + units[index].suffix
  }

  private static func compact(_ value: Double) -> String {
    let text = value >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
  }

  /// `$0.00`, with more digits for small amounts.
  static func dollars(_ value: Double) -> String {
    guard value.isFinite else { return "$0.00" }
    if value > 0, value < 0.01 { return "<$0.01" }
    return String(format: "$%.2f", value)
  }
}
