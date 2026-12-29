import Foundation
import Testing

@testable import PluginQuickCalc

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Suite("QuickCalcCurrencyConverter")
struct QuickCalcCurrencyConverterTests {
  @Test("Converts offline using bundled static reference rates")
  func offlineConversion() throws {
    let result = try #require(
      try CurrencyConverter.parseAndConvert("100 USD in EUR", rates: .bundledReference))
    #expect(result.from == .usd)
    #expect(result.to == .eur)
    #expect(abs(result.converted - (100.0 / 1.08)) < 1e-9)
    #expect(result.sourceDescription.contains("Offline rates"))
  }

  @Test("Strict URL pinning accepts only canonical Frankfurter v2 endpoint")
  func urlPinning() {
    #expect(FrankfurterRateSession.isAllowedURL(FrankfurterRateSession.latestRatesURL))
    #expect(
      FrankfurterRateSession.latestRatesURL.absoluteString.hasPrefix(
        "https://api.frankfurter.dev/v2/rates?base=EUR&quotes="))
    #expect(
      FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/v2/rates?base=EUR&quotes=USD,GBP")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "http://api.frankfurter.dev/v2/rates?base=EUR&quotes=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev./v2/rates?base=EUR&quotes=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://user@api.frankfurter.dev/v2/rates?base=EUR&quotes=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev:8443/v2/rates?base=EUR&quotes=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/other?base=EUR&quotes=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/latest?from=EUR&to=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/v2/rates?base=USD&quotes=EUR")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/v2/rates?quotes=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/v2/rates?base=EUR")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/v2/rates?base=EUR&base=EUR&quotes=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/v2/rates?base=EUR&quotes=USD&quotes=GBP")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/v2/rates?base=EUR&quotes=USD&extra=1")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.dev/v2/rates?base=EUR&quotes=USD#frag")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.app/latest?from=EUR&to=USD")!))
  }

  @Test("Rejects redirects (302), wrong Content-Type, oversized bodies, and invalid v2 JSON")
  func responseValidation() async throws {
    let client = QuickCalcFakeHTTPClient()
    let session = FrankfurterRateSession(client: client)

    // 302 redirect response (returned as non-error when redirect delegate returns nil).
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        statusCode: 302, body: QuickCalcFakeHTTPClient.validFrankfurterJSON)
    }
    await #expect(throws: CurrencyError.invalidStatus(302)) {
      try await session.fetchLatestRates()
    }

    // Wrong content type.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(contentType: "text/html", body: "<html></html>")
    }
    await #expect(throws: CurrencyError.invalidContentType) {
      try await session.fetchLatestRates()
    }

    // Over 64 KiB body.
    client.setHandler { _, _ in
      let huge = String(repeating: " ", count: FrankfurterRateSession.maximumResponseBytes + 10)
      return QuickCalcFakeHTTPClient.jsonResponse(body: huge)
    }
    await #expect(throws: CurrencyError.responseTooLarge) {
      try await session.fetchLatestRates()
    }

    // Empty array rejected.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(body: "[]")
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Partial currency set must be rejected (no mixing stale + live rates).
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body: #"[{"date":"2026-12-20","base":"EUR","quote":"USD","rate":1.10}]"#)
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Duplicate quote must be rejected.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body: """
          [
            {"date":"2026-12-20","base":"EUR","quote":"USD","rate":1.10},
            {"date":"2026-12-20","base":"EUR","quote":"USD","rate":1.11},
            {"date":"2026-12-20","base":"EUR","quote":"GBP","rate":0.84},
            {"date":"2026-12-20","base":"EUR","quote":"PLN","rate":4.25},
            {"date":"2026-12-20","base":"EUR","quote":"JPY","rate":165.0},
            {"date":"2026-12-20","base":"EUR","quote":"CHF","rate":0.95},
            {"date":"2026-12-20","base":"EUR","quote":"CAD","rate":1.50},
            {"date":"2026-12-20","base":"EUR","quote":"AUD","rate":1.66}
          ]
          """)
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Unknown quote must be rejected.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body: """
          [
            {"date":"2026-12-20","base":"EUR","quote":"USD","rate":1.10},
            {"date":"2026-12-20","base":"EUR","quote":"GBP","rate":0.84},
            {"date":"2026-12-20","base":"EUR","quote":"PLN","rate":4.25},
            {"date":"2026-12-20","base":"EUR","quote":"JPY","rate":165.0},
            {"date":"2026-12-20","base":"EUR","quote":"CHF","rate":0.95},
            {"date":"2026-12-20","base":"EUR","quote":"CAD","rate":1.50},
            {"date":"2026-12-20","base":"EUR","quote":"AUD","rate":1.66},
            {"date":"2026-12-20","base":"EUR","quote":"XYZ","rate":2.00}
          ]
          """)
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Wrong base must be rejected.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body: """
          [
            {"date":"2026-12-20","base":"USD","quote":"EUR","rate":0.91},
            {"date":"2026-12-20","base":"EUR","quote":"GBP","rate":0.84},
            {"date":"2026-12-20","base":"EUR","quote":"PLN","rate":4.25},
            {"date":"2026-12-20","base":"EUR","quote":"JPY","rate":165.0},
            {"date":"2026-12-20","base":"EUR","quote":"CHF","rate":0.95},
            {"date":"2026-12-20","base":"EUR","quote":"CAD","rate":1.50},
            {"date":"2026-12-20","base":"EUR","quote":"AUD","rate":1.66}
          ]
          """)
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Invalid ISO date must be rejected.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body: """
          [
            {"date":"2026-13-01","base":"EUR","quote":"USD","rate":1.10},
            {"date":"2026-12-20","base":"EUR","quote":"GBP","rate":0.84},
            {"date":"2026-12-20","base":"EUR","quote":"PLN","rate":4.25},
            {"date":"2026-12-20","base":"EUR","quote":"JPY","rate":165.0},
            {"date":"2026-12-20","base":"EUR","quote":"CHF","rate":0.95},
            {"date":"2026-12-20","base":"EUR","quote":"CAD","rate":1.50},
            {"date":"2026-12-20","base":"EUR","quote":"AUD","rate":1.66}
          ]
          """)
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Boolean rate value must be rejected.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body: """
          [
            {"date":"2026-12-20","base":"EUR","quote":"USD","rate":true},
            {"date":"2026-12-20","base":"EUR","quote":"GBP","rate":0.84},
            {"date":"2026-12-20","base":"EUR","quote":"PLN","rate":4.25},
            {"date":"2026-12-20","base":"EUR","quote":"JPY","rate":165.0},
            {"date":"2026-12-20","base":"EUR","quote":"CHF","rate":0.95},
            {"date":"2026-12-20","base":"EUR","quote":"CAD","rate":1.50},
            {"date":"2026-12-20","base":"EUR","quote":"AUD","rate":1.66}
          ]
          """)
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Valid v2 response with mixed dates selects the latest date.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body: """
          [
            {"date":"2026-12-20","base":"EUR","quote":"USD","rate":1.10},
            {"date":"2026-12-22","base":"EUR","quote":"GBP","rate":0.84},
            {"date":"2026-12-28","base":"EUR","quote":"PLN","rate":4.25},
            {"date":"2026-12-21","base":"EUR","quote":"JPY","rate":165.0},
            {"date":"2026-12-20","base":"EUR","quote":"CHF","rate":0.95},
            {"date":"2026-12-24","base":"EUR","quote":"CAD","rate":1.50},
            {"date":"2026-12-28","base":"EUR","quote":"AUD","rate":1.6425}
          ]
          """)
    }
    let fetched = try await session.fetchLatestRates()
    #expect(fetched.source == .manualRefresh)
    #expect(fetched.dateLabel == "2026-12-28")
    #expect(fetched.rate(for: .pln) == 4.25)
    #expect(fetched.rate(for: .aud) == 1.6425)
  }
}
