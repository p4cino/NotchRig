import Foundation

/// Usage of a personal GitHub Copilot plan this month, from GitHub's billing REST API.
///
/// GitHub documents one report for plans on usage-based billing (AI credits) and one for plans that
/// kept request-based billing. Neither includes the allowance, so the user enters it.
struct CopilotUsageProvider: QuotaProvider {
  static let host = "api.github.com"
  static let apiVersion = "2026-03-10"

  let id = QuotaProviderID.copilot
  let minimumInterval: TimeInterval = 300
  let http: QuotaHTTPSession
  let credential: String
  let username: String
  let billing: CopilotSettings.Billing
  let monthlyAllowance: Double

  init(
    http: any QuotaHTTPClient, credential: String, username: String,
    billing: CopilotSettings.Billing, monthlyAllowance: Double
  ) {
    self.http = QuotaHTTPSession(client: http, host: Self.host, secret: credential)
    self.credential = credential
    self.username = username
    self.billing = billing
    self.monthlyAllowance = monthlyAllowance
  }

  func fetch(now: Date) async throws -> QuotaReading {
    guard CopilotSettings.isValidUsername(username) else {
      throw QuotaError.notConfigured(L10n.string("your GitHub username"))
    }
    guard monthlyAllowance > 0 else {
      throw QuotaError.notConfigured(L10n.string("the monthly allowance"))
    }
    let month = BillingMonth(containing: now)
    guard let url = Self.url(username: username, billing: billing, month: month) else {
      throw QuotaError.blockedRequest
    }
    let (data, _) = try await http.get(
      url,
      headers: [
        "Authorization": "Bearer \(credential)",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": Self.apiVersion,
      ], now: now)
    let used = try Self.parse(data, billing: billing)
    let label: String
    let detail: String
    switch billing {
    case .aiCredits:
      label = L10n.string("AI credits this month")
      detail = L10n.format(
        "%1$@ of %2$@ included", quotaDollars(used), quotaDollars(monthlyAllowance))
    case .premiumRequests:
      label = L10n.string("Premium requests this month")
      detail = L10n.format(
        "%1$@ of %2$@ requests", quotaNumber(used), quotaNumber(monthlyAllowance))
    }
    let window = QuotaWindow(
      id: "month", label: label, usedFraction: used / monthlyAllowance, resetsAt: month.end,
      detail: detail)
    return QuotaReading(windows: [window], fetchedAt: now)
  }

  static func url(username: String, billing: CopilotSettings.Billing, month: BillingMonth) -> URL? {
    guard CopilotSettings.isValidUsername(username) else { return nil }
    let report =
      switch billing {
      case .aiCredits: "ai_credit"
      case .premiumRequests: "premium_request"
      }
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.path = "/users/\(username)/settings/billing/\(report)/usage"
    components.queryItems = [
      URLQueryItem(name: "year", value: String(month.year)),
      URLQueryItem(name: "month", value: String(month.month)),
    ]
    return components.url
  }

  /// Total used this month: USD for AI credits, requests for premium requests.
  static func parse(_ data: Data, billing: CopilotSettings.Billing) throws -> Double {
    guard
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let items = object["usageItems"] as? [[String: Any]]
    else { throw QuotaError.unreadableResponse }
    let field =
      switch billing {
      case .aiCredits: "grossAmount"
      case .premiumRequests: "grossQuantity"
      }
    var total = 0.0
    for item in items {
      guard let value = quotaDouble(item[field]), value.isFinite else {
        throw QuotaError.unreadableResponse
      }
      total += max(value, 0)
    }
    // Two huge but finite numbers can still add up to infinity.
    guard total.isFinite else { throw QuotaError.unreadableResponse }
    return total
  }
}
