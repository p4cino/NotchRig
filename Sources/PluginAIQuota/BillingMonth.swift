import Foundation

/// The calendar month both billing APIs report on. Anthropic and GitHub bill in UTC.
struct BillingMonth: Hashable, Sendable {
  let start: Date
  /// The first instant of the next month, which is when usage starts over.
  let end: Date
  let year: Int
  let month: Int

  init(containing date: Date) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let interval = calendar.dateInterval(of: .month, for: date)!
    start = interval.start
    end = interval.end
    year = calendar.component(.year, from: date)
    month = calendar.component(.month, from: date)
  }

  /// `2026-12-01T00:00:00Z`.
  var startTimestamp: String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: start)
  }
}

/// `$1,234.50`-style text without relying on the user's locale or currency settings.
func quotaDollars(_ value: Double) -> String {
  let rounded = (value * 100).rounded() / 100
  return String(format: "$%.2f", rounded)
}

/// A count or amount without a trailing `.0`. Never traps: the input may come from a server.
func quotaNumber(_ value: Double) -> String {
  guard value.isFinite else { return "?" }
  return value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.1f", value)
}

/// A JSON number, whether the parser produced an `Int` or a `Double`.
func quotaDouble(_ value: Any?) -> Double? {
  if let double = value as? Double { return double }
  if let int = value as? Int { return Double(int) }
  return nil
}
