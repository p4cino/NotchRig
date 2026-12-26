import Foundation
import Testing

@testable import PluginAIQuota

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// MARK: Claude

private func claude(
  _ client: StubQuotaHTTPClient, budget: Double = 100, key: String = quotaSecret
) -> ClaudeCostProvider {
  ClaudeCostProvider(http: client, credential: key, monthlyBudgetUSD: budget)
}

private func costPage(_ amounts: [String], hasMore: Bool = false, next: String? = nil) -> String {
  let results = amounts.map { #"{"amount":"\#($0)","currency":"USD","cost_type":"tokens"}"# }
  let nextPage = next.map { #""\#($0)""# } ?? "null"
  return """
    {"data":[{"starting_at":"2026-12-01T00:00:00Z","ending_at":"2026-12-02T00:00:00Z",
    "results":[\(results.joined(separator: ","))]}],"has_more":\(hasMore),"next_page":\(nextPage)}
    """
}

struct ClaudeCostProviderTests {
  @Test func requestsTheCostReportOfTheCurrentUTCMonthWithTheAdminKeyInHeaders() async throws {
    let client = StubQuotaHTTPClient(json: costPage(["100"]))
    _ = try await claude(client).fetch(now: quotaNow)
    let request = try #require(await client.requests.first)
    let url = try #require(request.url)
    #expect(url.scheme == "https")
    #expect(url.host == "api.anthropic.com")
    #expect(url.path == "/v1/organizations/cost_report")
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(query.first { $0.name == "starting_at" }?.value == "2026-12-01T00:00:00Z")
    #expect(query.first { $0.name == "limit" }?.value == "31")
    #expect(request.value(forHTTPHeaderField: "x-api-key") == quotaSecret)
    #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(!url.absoluteString.contains(quotaSecret))
  }

  @Test func monthBoundaryIsComputedInUTC() async throws {
    // 2026-12-31T23:30:00Z is still December in UTC, whatever the time zone of this Mac is.
    let lateDecember = Date(timeIntervalSince1970: 1_798_759_800)
    let client = StubQuotaHTTPClient(json: costPage([]))
    let reading = try await claude(client).fetch(now: lateDecember)
    let url = try #require(await client.requests.first?.url)
    #expect(url.absoluteString.contains("starting_at=2026-12-01T00:00:00Z"))
    #expect(reading.windows.first?.resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
  }

  @Test func sumsCentsAcrossResultsIntoDollarsAgainstTheBudget() async throws {
    let client = StubQuotaHTTPClient(json: costPage(["1200", "33.5", "0.5"]))
    let reading = try await claude(client, budget: 100).fetch(now: quotaNow)
    let window = try #require(reading.windows.first)
    #expect(window.id == "month")
    #expect(window.percent == 12)
    #expect(window.detail == "$12.34 of $100.00 budget")
    #expect(reading.fetchedAt == quotaNow)
  }

  @Test func followsPaginationAndSumsEveryPage() async throws {
    let client = StubQuotaHTTPClient { request in
      let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
        .queryItems?.first { $0.name == "page" }?.value
      return page == nil
        ? .init(body: costPage(["1000"], hasMore: true, next: "page_MjAyNS0="))
        : .init(body: costPage(["500"]))
    }
    let reading = try await claude(client, budget: 100).fetch(now: quotaNow)
    #expect(reading.windows.first?.detail == "$15.00 of $100.00 budget")
    #expect(await client.requests.count == 2)
  }

  @Test func refusesAPaginationTokenThatIsNotTheDocumentedShape() async throws {
    let client = StubQuotaHTTPClient(json: costPage(["1"], hasMore: true, next: "a&b=c d"))
    await #expect(throws: QuotaError.unreadableResponse) {
      try await claude(client).fetch(now: quotaNow)
    }
    #expect(await client.requests.count == 1)
  }

  @Test func stopsPagingEndlessly() async throws {
    let client = StubQuotaHTTPClient(json: costPage(["1"], hasMore: true, next: "page_x"))
    await #expect(throws: QuotaError.unreadableResponse) {
      try await claude(client).fetch(now: quotaNow)
    }
    #expect(await client.requests.count == ClaudeCostProvider.maximumPages)
  }

  @Test(arguments: [
    "not json", "[]", #"{"data":"x"}"#, #"{"data":[{"results":[{"amount":12,"currency":"USD"}]}]}"#,
    #"{"data":[{"results":[{"amount":"abc","currency":"USD"}]}]}"#,
    #"{"data":[{"results":[{"amount":"5","currency":"EUR"}]}]}"#,
  ])
  func rejectsReportsItCannotTrust(_ body: String) async throws {
    let client = StubQuotaHTTPClient(json: body)
    await #expect(throws: QuotaError.unreadableResponse) {
      try await claude(client).fetch(now: quotaNow)
    }
  }

  @Test func zeroBudgetNeedsSetupAndSendsNothing() async throws {
    let client = StubQuotaHTTPClient()
    await #expect(throws: QuotaError.notConfigured("a monthly budget")) {
      try await claude(client, budget: 0).fetch(now: quotaNow)
    }
    #expect(await client.requests.isEmpty)
  }

  @Test func overspendingIsReportedAboveOneHundredPercent() async throws {
    let client = StubQuotaHTTPClient(json: costPage(["25000"]))
    let reading = try await claude(client, budget: 100).fetch(now: quotaNow)
    #expect(reading.windows.first?.percent == 250)
  }

  @Test func aMissingReportIsExplainedAsPossiblyRetired() async throws {
    let client = StubQuotaHTTPClient(json: "{}", status: 404)
    do {
      _ = try await claude(client).fetch(now: quotaNow)
      Issue.record("expected a failure")
    } catch let error as QuotaError {
      #expect(error.description.contains("retired"))
      #expect(!error.needsUserAction)
    }
  }

  @Test func errorsAreMappedAndNeverContainTheKey() async throws {
    for (status, headers, body) in [
      (401, [String: String](), "{}"),
      (429, ["retry-after": "60"], "{}"),
      (500, [:], #"{"error":{"type":"x","message":"key \#(quotaSecret) is bad"}}"#),
    ] {
      let client = StubQuotaHTTPClient(json: body, status: status, headers: headers)
      do {
        _ = try await claude(client).fetch(now: quotaNow)
        Issue.record("expected a failure")
      } catch let error as QuotaError {
        #expect(!error.description.contains(quotaSecret))
        if status == 429 { #expect(error == .rateLimited(until: quotaNow.addingTimeInterval(60))) }
        if status == 401 { #expect(error == .unauthorized) }
      }
    }
  }
}

// MARK: Copilot

private func copilot(
  _ client: StubQuotaHTTPClient, username: String = "octocat",
  billing: CopilotSettings.Billing = .aiCredits, allowance: Double = 10
) -> CopilotUsageProvider {
  CopilotUsageProvider(
    http: client, credential: "github_pat_SECRET", username: username, billing: billing,
    monthlyAllowance: allowance)
}

private func usage(_ items: [(amount: Double, quantity: Double)]) -> String {
  let rows = items.map {
    #"{"product":"Copilot","sku":"x","model":"m","unitType":"u","pricePerUnit":0.01,"grossQuantity":\#($0.quantity),"grossAmount":\#($0.amount),"discountQuantity":0,"discountAmount":0,"netQuantity":0,"netAmount":0}"#
  }
  return
    #"{"timePeriod":{"year":2026,"month":12},"user":"octocat","usageItems":[\#(rows.joined(separator: ","))]}"#
}

struct CopilotUsageProviderTests {
  @Test func aiCreditsUseTheCreditReportAndTheGrossAmountInDollars() async throws {
    let client = StubQuotaHTTPClient(json: usage([(2.5, 250), (4.0, 400)]))
    let reading = try await copilot(client, allowance: 10).fetch(now: quotaNow)
    let request = try #require(await client.requests.first)
    let url = try #require(request.url)
    #expect(url.host == "api.github.com")
    #expect(url.path == "/users/octocat/settings/billing/ai_credit/usage")
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(query.first { $0.name == "year" }?.value == "2026")
    #expect(query.first { $0.name == "month" }?.value == "12")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer github_pat_SECRET")
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
    #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2026-03-10")
    #expect(!url.absoluteString.contains("SECRET"))
    let window = try #require(reading.windows.first)
    #expect(window.percent == 65)
    #expect(window.detail == "$6.50 of $10.00 included")
  }

  @Test func premiumRequestsUseTheRequestReportAndTheGrossQuantity() async throws {
    let client = StubQuotaHTTPClient(json: usage([(1, 120), (1, 30)]))
    let reading = try await copilot(client, billing: .premiumRequests, allowance: 300)
      .fetch(now: quotaNow)
    let url = try #require(await client.requests.first?.url)
    #expect(url.path == "/users/octocat/settings/billing/premium_request/usage")
    let window = try #require(reading.windows.first)
    #expect(window.percent == 50)
    #expect(window.detail == "150 of 300 requests")
  }

  @Test func theWindowResetsAtTheStartOfNextMonthUTC() async throws {
    let client = StubQuotaHTTPClient(json: usage([]))
    let reading = try await copilot(client).fetch(now: quotaNow)
    #expect(reading.windows.first?.resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
    #expect(reading.windows.first?.percent == 0)
  }

  @Test(arguments: ["", "../orgs/x", "a/b", "octo cat", "-bad", "bad-", "a?b=c", "é", "a%2Fb"])
  func aUsernameThatIsNotALoginNeverBecomesAPath(_ name: String) async throws {
    let client = StubQuotaHTTPClient()
    await #expect(throws: QuotaError.notConfigured("your GitHub username")) {
      try await copilot(client, username: name).fetch(now: quotaNow)
    }
    #expect(await client.requests.isEmpty)
  }

  @Test func withoutAnAllowanceThereIsNothingToDivideBy() async throws {
    let client = StubQuotaHTTPClient()
    await #expect(throws: QuotaError.notConfigured("the monthly allowance")) {
      try await copilot(client, allowance: 0).fetch(now: quotaNow)
    }
    #expect(await client.requests.isEmpty)
  }

  @Test(arguments: [
    "garbage", #"{"user":"x"}"#, #"{"usageItems":[{"grossAmount":"1"}]}"#,
    #"{"usageItems":[{"grossQuantity":1}]}"#,
  ])
  func rejectsReportsItCannotTrust(_ body: String) async throws {
    let client = StubQuotaHTTPClient(json: body)
    await #expect(throws: QuotaError.unreadableResponse) {
      try await copilot(client).fetch(now: quotaNow)
    }
  }

  @Test func aTokenThatMayNotReadBillingIsAPermissionProblemNotARateLimit() async throws {
    let client = StubQuotaHTTPClient(json: #"{"message":"Resource not accessible"}"#, status: 403)
    await #expect(throws: QuotaError.forbidden) {
      try await copilot(client).fetch(now: quotaNow)
    }
  }

  @Test func negativeLineItemsDoNotReduceTheTotal() async throws {
    let client = StubQuotaHTTPClient(json: usage([(5, 500), (-3, -300)]))
    let reading = try await copilot(client, allowance: 10).fetch(now: quotaNow)
    #expect(reading.windows.first?.percent == 50)
  }
}
