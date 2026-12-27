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

  @Test("Strict URL pinning accepts only canonical Frankfurter endpoint")
  func urlPinning() {
    #expect(FrankfurterRateSession.isAllowedURL(FrankfurterRateSession.latestRatesURL))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "http://api.frankfurter.app/latest?from=EUR&to=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.app./latest?from=EUR&to=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://user@api.frankfurter.app/latest?from=EUR&to=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.app:8443/latest?from=EUR&to=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.app/other?from=EUR&to=USD")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.app/latest?from=USD&to=EUR")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.app/latest?from=EUR&to=USD&extra=1")!))
    #expect(
      !FrankfurterRateSession.isAllowedURL(
        URL(string: "https://api.frankfurter.app/latest?from=EUR&to=USD#frag")!))
  }

  @Test("Rejects redirects (302), wrong Content-Type, oversized bodies, and partial JSON")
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

    // Partial currency set must be rejected (no mixing stale + live rates).
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body: #"{"amount":1.0,"base":"EUR","date":"2026-12-20","rates":{"USD":1.10}}"#)
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Boolean amount must be rejected.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body:
          #"{"amount":true,"base":"EUR","date":"2026-12-20","rates":{"USD":1.10,"GBP":0.84,"PLN":4.25,"JPY":165.0,"CHF":0.95,"CAD":1.50,"AUD":1.66}}"#
      )
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Boolean rate value must be rejected.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(
        body:
          #"{"amount":1.0,"base":"EUR","date":"2026-12-20","rates":{"USD":true,"GBP":0.84,"PLN":4.25,"JPY":165.0,"CHF":0.95,"CAD":1.50,"AUD":1.66}}"#
      )
    }
    await #expect(throws: CurrencyError.invalidResponse) {
      try await session.fetchLatestRates()
    }

    // Valid response succeeds.
    client.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(body: QuickCalcFakeHTTPClient.validFrankfurterJSON)
    }
    let fetched = try await session.fetchLatestRates()
    #expect(fetched.source == .manualRefresh)
    #expect(fetched.dateLabel == "2026-12-20")
    #expect(fetched.rate(for: .pln) == 4.25)
  }
}
