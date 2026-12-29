import Foundation

/// Spend of an Anthropic organization this month, from the Admin API's cost report.
///
/// The report says what was spent, not what the limit is, so the user's monthly budget is the
/// denominator. The endpoint is marked legacy in Anthropic's documentation.
struct ClaudeCostProvider: QuotaProvider {
  static let host = "api.anthropic.com"
  static let path = "/v1/organizations/cost_report"
  /// A month has at most 31 daily buckets, which `limit` allows in one page. Pages beyond a few
  /// mean the service does not behave as documented.
  static let maximumPages = 3

  let id = QuotaProviderID.claude
  let minimumInterval: TimeInterval = 300
  let http: QuotaHTTPSession
  let credential: String
  let monthlyBudgetUSD: Double

  init(http: any QuotaHTTPClient, credential: String, monthlyBudgetUSD: Double) {
    self.http = QuotaHTTPSession(client: http, host: Self.host, secret: credential)
    self.credential = credential
    self.monthlyBudgetUSD = monthlyBudgetUSD
  }

  func fetch(now: Date) async throws -> QuotaReading {
    guard monthlyBudgetUSD > 0 else {
      throw QuotaError.notConfigured(L10n.string("a monthly budget"))
    }
    let month = BillingMonth(containing: now)
    var cents = Decimal(0)
    var page: String?
    for _ in 0..<Self.maximumPages {
      guard let url = Self.url(month: month, page: page) else { throw QuotaError.blockedRequest }
      let data: Data
      do {
        data = try await http.get(
          url,
          headers: [
            "x-api-key": credential, "anthropic-version": "2023-06-01",
            "Accept": "application/json",
          ], now: now
        ).0
      } catch QuotaError.notFound {
        // An unknown route and an unknown account look the same, and this report is legacy.
        throw QuotaError.server(
          status: 404,
          message: L10n.string(
            "Anthropic did not find the cost report. It may have been retired."))
      }
      let report = try Self.parse(data)
      cents += report.cents
      guard report.hasMore else {
        let spent = max(NSDecimalNumber(decimal: cents / 100).doubleValue, 0)
        // A decimal that overflowed has no meaningful number.
        guard spent.isFinite else { throw QuotaError.unreadableResponse }
        return reading(spent: spent, month: month, now: now)
      }
      guard let next = report.nextPage, Self.isValidPageToken(next) else {
        throw QuotaError.unreadableResponse
      }
      page = next
    }
    throw QuotaError.unreadableResponse
  }

  private func reading(spent: Double, month: BillingMonth, now: Date) -> QuotaReading {
    let window = QuotaWindow(
      id: "month", label: L10n.string("Spend this month"), usedFraction: spent / monthlyBudgetUSD,
      resetsAt: month.end,
      detail: L10n.format(
        "%1$@ of %2$@ budget", quotaDollars(spent), quotaDollars(monthlyBudgetUSD)))
    return QuotaReading(windows: [window], fetchedAt: now)
  }

  static func url(month: BillingMonth, page: String?) -> URL? {
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.path = path
    var items = [
      URLQueryItem(name: "starting_at", value: month.startTimestamp),
      URLQueryItem(name: "limit", value: "31"),
    ]
    if let page { items.append(URLQueryItem(name: "page", value: page)) }
    components.queryItems = items
    return components.url
  }

  /// The token comes from the server and goes back into a query, so only its documented shape is
  /// accepted.
  static func isValidPageToken(_ token: String) -> Bool {
    guard (1...256).contains(token.utf8.count) else { return false }
    return token.utf8.allSatisfy {
      (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
        || $0 == 0x5F || $0 == 0x2D || $0 == 0x3D
    }
  }

  struct Report: Equatable {
    /// Lowest currency units. The report is in USD.
    var cents: Decimal
    var hasMore: Bool
    var nextPage: String?
  }

  static func parse(_ data: Data) throws -> Report {
    guard
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let buckets = object["data"] as? [[String: Any]]
    else { throw QuotaError.unreadableResponse }
    var cents = Decimal(0)
    for bucket in buckets {
      for result in bucket["results"] as? [[String: Any]] ?? [] {
        // Amounts of another currency would silently add up wrong.
        if let currency = result["currency"] as? String, currency != "USD" {
          throw QuotaError.unreadableResponse
        }
        guard
          let text = result["amount"] as? String,
          let amount = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
        else { throw QuotaError.unreadableResponse }
        cents += amount
      }
    }
    return Report(
      cents: cents, hasMore: object["has_more"] as? Bool ?? false,
      nextPage: object["next_page"] as? String)
  }
}
