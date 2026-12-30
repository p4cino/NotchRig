import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Supported currencies for offline static and optional manual Frankfurter conversion.
enum CurrencyCode: String, CaseIterable, Identifiable, Codable, Sendable {
  case usd = "USD"
  case eur = "EUR"
  case gbp = "GBP"
  case pln = "PLN"
  case jpy = "JPY"
  case chf = "CHF"
  case cad = "CAD"
  case aud = "AUD"

  var id: String { rawValue }

  static let nonBaseCodes: [CurrencyCode] = allCases.filter { $0 != .eur }
}

/// Errors from currency validation or manual HTTPS rate fetching.
enum CurrencyError: Error, Equatable, Sendable {
  case refreshDisabled
  case blockedRequest
  case invalidStatus(Int)
  case invalidContentType
  case responseTooLarge
  case invalidResponse
  case invalidRate(CurrencyCode)
  case network
  case notFinite

  var userMessage: String {
    switch self {
    case .refreshDisabled:
      L10n.string("Manual currency refresh is turned off in Settings.")
    case .blockedRequest:
      L10n.string("Blocked unexpected network request.")
    case .invalidStatus(let status):
      L10n.format("Rate server returned HTTP %lld.", status)
    case .invalidContentType:
      L10n.string("Rate server returned an unexpected content type.")
    case .responseTooLarge:
      L10n.string("Rate server response exceeded 64 KiB.")
    case .invalidResponse:
      L10n.string("Rate server returned invalid data.")
    case .invalidRate(let code):
      L10n.format("Invalid rate for %@. Rates must be positive finite numbers.", code.rawValue)
    case .network:
      L10n.string("Could not reach api.frankfurter.dev.")
    case .notFinite:
      L10n.string("Conversion result overflows.")
    }
  }
}

/// EUR-based exchange rate table (1 EUR = `rates[code]`).
struct CurrencyRates: Codable, Equatable, Sendable {
  enum Source: String, Codable, Sendable {
    case staticReference
    case userEdited
    case manualRefresh
  }

  static let maximumValidRate = 1_000_000.0
  static let defaultDateLabel = L10n.string("Static reference (offline)")

  /// Bundled offline reference rates relative to EUR. Zero network calls are ever made to load
  /// these values. Users can edit any rate in Settings or explicitly opt into manual Refresh.
  static let bundledReference = CurrencyRates(
    ratesPerEUR: [
      .eur: 1.0,
      .usd: 1.08,
      .gbp: 0.85,
      .pln: 4.30,
      .jpy: 162.0,
      .chf: 0.94,
      .cad: 1.49,
      .aud: 1.65,
    ],
    dateLabel: defaultDateLabel,
    source: .staticReference
  )

  var ratesPerEUR: [CurrencyCode: Double]
  var dateLabel: String
  var source: Source

  func rate(for code: CurrencyCode) -> Double? {
    if code == .eur { return 1.0 }
    guard let value = ratesPerEUR[code], Self.isValidRate(value) else { return nil }
    return value
  }

  mutating func setRate(_ value: Double, for code: CurrencyCode, dateLabel: String)
    throws(CurrencyError)
  {
    guard code != .eur else { return }
    guard Self.isValidRate(value) else { throw .invalidRate(code) }
    ratesPerEUR[code] = value
    self.dateLabel = dateLabel
    self.source = .userEdited
  }

  func validateAll() throws(CurrencyError) {
    for code in CurrencyCode.nonBaseCodes {
      guard let value = ratesPerEUR[code], Self.isValidRate(value) else {
        throw .invalidRate(code)
      }
    }
  }

  static func isValidRate(_ value: Double) -> Bool {
    value.isFinite && value > 0 && value < maximumValidRate
  }

  var sourceDescription: String {
    switch source {
    case .staticReference:
      L10n.format("Offline rates · %@", dateLabel)
    case .userEdited:
      L10n.format("Custom rates · %@", dateLabel)
    case .manualRefresh:
      "Frankfurter · \(dateLabel)"
    }
  }
}

/// Successful currency conversion result.
struct CurrencyConversionResult: Equatable, Sendable {
  let amount: Double
  let from: CurrencyCode
  let to: CurrencyCode
  let converted: Double
  let formattedInput: String
  let formattedValue: String
  let sourceDescription: String
}

/// Pure offline currency math using the active `CurrencyRates` table.
enum CurrencyConverter {
  static func convert(
    _ amount: Double,
    from: CurrencyCode,
    to: CurrencyCode,
    rates: CurrencyRates
  ) throws(CurrencyError) -> CurrencyConversionResult {
    guard amount.isFinite else { throw .notFinite }
    guard let fromRate = rates.rate(for: from) else { throw .invalidRate(from) }
    guard let toRate = rates.rate(for: to) else { throw .invalidRate(to) }

    let inEUR = from == .eur ? amount : amount / fromRate
    let result = to == .eur ? inEUR : inEUR * toRate
    guard result.isFinite else { throw .notFinite }

    let normalized = result == 0 ? 0 : result
    let formattedAmount = formatCurrencyValue(amount)
    let formattedConverted = formatCurrencyValue(normalized)
    return CurrencyConversionResult(
      amount: amount,
      from: from,
      to: to,
      converted: normalized,
      formattedInput: "\(formattedAmount) \(from.rawValue)",
      formattedValue: "\(formattedConverted) \(to.rawValue)",
      sourceDescription: rates.sourceDescription
    )
  }

  static func parseAndConvert(_ input: String, rates: CurrencyRates)
    throws(CurrencyError) -> CurrencyConversionResult?
  {
    guard let parts = ConversionQueryParser.split(input) else { return nil }
    guard let from = CurrencyCode(rawValue: parts.fromToken.uppercased()),
      let to = CurrencyCode(rawValue: parts.toToken.uppercased())
    else {
      return nil
    }
    return try convert(parts.value, from: from, to: to, rates: rates)
  }

  static func formatCurrencyValue(_ raw: Double) -> String {
    let value = raw == 0 ? 0 : raw
    guard value.isFinite else { return "undefined" }
    let mag = abs(value)
    if mag > 0 && mag < 0.01 {
      return MathEvaluator.formatNumber(value)
    }
    return String(format: "%.2f", value)
  }
}

/// Sends pinned HTTPS requests for currency rates. Replaced in tests with a fake.
protocol CurrencyRateHTTPClient: Sendable {
  func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse)
  func cancelAll()
}

/// Strict pinned HTTPS client targeting only `https://api.frankfurter.dev/v2/rates?base=EUR&quotes=...`.
struct FrankfurterRateSession: Sendable {
  static let pinnedHost = "api.frankfurter.dev"
  static let pinnedPath = "/v2/rates"
  static let maximumResponseBytes = 64 * 1024  // 64 KiB

  static let latestRatesURL: URL = {
    let targets = CurrencyCode.nonBaseCodes.map(\.rawValue).joined(separator: ",")
    return URL(string: "https://api.frankfurter.dev/v2/rates?base=EUR&quotes=\(targets)")!
  }()

  let client: any CurrencyRateHTTPClient

  func fetchLatestRates() async throws -> CurrencyRates {
    let url = Self.latestRatesURL
    guard Self.isAllowedURL(url) else { throw CurrencyError.blockedRequest }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    request.setValue("NotchRig", forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    // Disable compression so the streaming cap measures actual bytes sent.
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

    let data: Data
    let response: HTTPURLResponse
    do {
      (data, response) = try await client.send(request, maxBytes: Self.maximumResponseBytes)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch let error as CurrencyError {
      throw error
    } catch {
      throw CurrencyError.network
    }

    try Task.checkCancellation()
    guard data.count <= Self.maximumResponseBytes else { throw CurrencyError.responseTooLarge }
    // Require exact 200 so a suppressed 3xx redirect (returned as non-error by URLSession) fails.
    guard response.statusCode == 200 else {
      throw CurrencyError.invalidStatus(response.statusCode)
    }
    if let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() {
      guard contentType.contains("application/json") else {
        throw CurrencyError.invalidContentType
      }
    } else {
      throw CurrencyError.invalidContentType
    }

    return try Self.parseRates(from: data)
  }

  /// Strict URL pinning: exact HTTPS scheme, exact lowercased host (no trailing dot), default
  /// port (nil or 443), no userinfo, no fragment, exact `/v2/rates` path, restricted query keys.
  static func isAllowedURL(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      components.host?.lowercased() == pinnedHost,
      components.user == nil,
      components.password == nil,
      components.port == nil || components.port == 443,
      components.fragment == nil,
      components.path == pinnedPath
    else { return false }

    guard let queryItems = components.queryItems, !queryItems.isEmpty else { return false }
    var hasBase = false
    var hasQuotes = false
    for item in queryItems {
      switch item.name {
      case "base":
        guard !hasBase, item.value == "EUR" else { return false }
        hasBase = true
      case "quotes":
        guard !hasQuotes, let raw = item.value, !raw.isEmpty else { return false }
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard !parts.isEmpty,
          parts.allSatisfy({ CurrencyCode(rawValue: String($0)) != nil })
        else { return false }
        hasQuotes = true
      default:
        return false
      }
    }
    return hasBase && hasQuotes
  }

  /// Validates the Frankfurter v2 JSON response strictly using pure Swift `JSONDecoder`
  /// (Linux-safe, rejects JSON booleans for rates). Rejects partial payloads so live and stale
  /// rates are never silently mixed.
  private struct FrankfurterV2Rate: Decodable {
    let date: String
    let base: String
    let quote: String
    let rate: Double
  }

  static func parseRates(from data: Data) throws(CurrencyError) -> CurrencyRates {
    guard data.count <= maximumResponseBytes else { throw .responseTooLarge }

    let entries: [FrankfurterV2Rate]
    do {
      entries = try JSONDecoder().decode([FrankfurterV2Rate].self, from: data)
    } catch {
      throw .invalidResponse
    }

    guard !entries.isEmpty else { throw .invalidResponse }

    var validated: [CurrencyCode: Double] = [.eur: 1.0]
    var latestDate: String?
    for entry in entries {
      guard entry.base == "EUR" else { throw .invalidResponse }
      guard isValidISODate(entry.date) else { throw .invalidResponse }
      guard let code = CurrencyCode(rawValue: entry.quote), validated[code] == nil else {
        throw .invalidResponse
      }
      guard CurrencyRates.isValidRate(entry.rate) else {
        throw .invalidRate(code)
      }
      validated[code] = entry.rate
      if let currentLatest = latestDate {
        if entry.date > currentLatest {
          latestDate = entry.date
        }
      } else {
        latestDate = entry.date
      }
    }

    for code in CurrencyCode.nonBaseCodes {
      guard validated[code] != nil else { throw .invalidResponse }
    }
    guard let dateLabel = latestDate else { throw .invalidResponse }

    return CurrencyRates(ratesPerEUR: validated, dateLabel: dateLabel, source: .manualRefresh)
  }

  private static func isValidISODate(_ text: String) -> Bool {
    guard text.utf8.count == 10 else { return false }
    let bytes = Array(text.utf8)
    for (idx, byte) in bytes.enumerated() {
      if idx == 4 || idx == 7 {
        guard byte == UInt8(ascii: "-") else { return false }
      } else {
        guard byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") else { return false }
      }
    }
    let month = Int(bytes[5] - UInt8(ascii: "0")) * 10 + Int(bytes[6] - UInt8(ascii: "0"))
    let day = Int(bytes[8] - UInt8(ascii: "0")) * 10 + Int(bytes[9] - UInt8(ascii: "0"))
    return (1...12).contains(month) && (1...31).contains(day)
  }
}
