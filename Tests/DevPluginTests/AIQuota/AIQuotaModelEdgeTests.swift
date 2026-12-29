import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import Testing

@testable import PluginAIQuota

private let clockStart = Date(timeIntervalSinceReferenceDate: 0)

struct QuotaNumberTests {
  @Test(arguments: [0.0, 1, 150, 12.5, 1e15, 1e300, -3, .infinity, -.infinity, .nan])
  func formattingNeverTrapsWhateverTheServerSends(_ value: Double) {
    // `Int(value)` used to trap for a whole number above 9.2e18.
    #expect(!quotaNumber(value).isEmpty)
    #expect(!quotaDollars(value).isEmpty)
  }

  @Test func wholeNumbersHaveNoFraction() {
    #expect(quotaNumber(150) == "150")
    #expect(quotaNumber(12.5) == "12.5")
  }

  @Test func absurdTotalsFromAServerAreRejectedNotShown() async throws {
    let huge = #"{"usageItems":[{"grossQuantity":1e308},{"grossQuantity":1e308}]}"#
    let client = StubQuotaHTTPClient(json: huge)
    let provider = CopilotUsageProvider(
      http: client, credential: "t", username: "octocat", billing: .premiumRequests,
      monthlyAllowance: 300)
    await #expect(throws: QuotaError.unreadableResponse) {
      try await provider.fetch(now: quotaNow)
    }
    // A merely huge number is shown without crashing.
    let large = StubQuotaHTTPClient(json: #"{"usageItems":[{"grossQuantity":1e300}]}"#)
    let reading = try await CopilotUsageProvider(
      http: large, credential: "t", username: "octocat", billing: .premiumRequests,
      monthlyAllowance: 300
    ).fetch(now: quotaNow)
    #expect(reading.windows.first?.usedFraction == QuotaWindow.maximumFraction)
  }

  @Test func anAmountThatOverflowsADecimalIsRejected() async throws {
    let body =
      #"{"data":[{"results":[{"amount":"1e300","currency":"USD"}]}],"has_more":false}"#
    let provider = ClaudeCostProvider(
      http: StubQuotaHTTPClient(json: body), credential: "k", monthlyBudgetUSD: 100)
    await #expect(throws: QuotaError.unreadableResponse) {
      try await provider.fetch(now: quotaNow)
    }
  }
}

@MainActor
struct AIQuotaModelEdgeTests {
  @Test func savingKeysForTwoProvidersAtOnceKeepsBoth() async throws {
    var configuration = quotaConfiguration(claude: true, copilot: true)
    configuration.claude.hasCredential = false
    configuration.copilot.hasCredential = false
    let fixture = try AIQuotaFixture(
      configuration: configuration, keychain: InMemoryKeychain([:]),
      providers: [
        ScriptedQuotaProvider(.claude, percent: 10), ScriptedQuotaProvider(.copilot, percent: 10),
      ])
    let model = try #require(fixture.model)

    model.saveCredential("sk-ant-admin01-AAAA", for: .claude)
    model.saveCredential("github_pat_BBBB", for: .copilot)
    try await waitUntil {
      model.configuration.claude.hasCredential && model.configuration.copilot.hasCredential
    }
    await settle()

    let keychain = try #require(fixture.keychain as? InMemoryKeychain)
    #expect(await keychain.secrets[quotaItem(.claude)] == "sk-ant-admin01-AAAA")
    #expect(await keychain.secrets[quotaItem(.copilot)] == "github_pat_BBBB")
    #expect(model.isPolling(.claude) && model.isPolling(.copilot))
  }

  @Test func saveReportsWhetherTheTextWasAccepted() async throws {
    let fixture = try AIQuotaFixture(keychain: InMemoryKeychain([:]))
    let model = try #require(fixture.model)
    #expect(model.saveCredential("good_key-123", for: .claude))
    #expect(!model.saveCredential("two words", for: .claude))
    #expect(!model.saveCredential("   ", for: .claude))
    #expect(!model.saveCredential("anything", for: .codex))
  }

  @Test func refreshAndEditsCannotBreakAnAnnouncedRateLimit() async throws {
    let until = clockStart.addingTimeInterval(1800)
    let provider = ScriptedQuotaProvider(
      .claude, [.failure(.rateLimited(until: until)), .success(quotaReading(.claude, [10]))])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await fixture.waitForPoll(provider, call: 1)

    model.refresh()
    await settle()
    #expect(provider.callCount == 1)
    #expect(model.notice?.contains("limiting requests") == true)

    let sleepsBefore = fixture.clock.sleepsStarted
    model.configuration.claude.monthlyBudgetUSD = 500
    // The pause is a sleep of its own; advancing before it exists would not end it.
    #expect(await fixture.clock.wait { fixture.clock.sleepsStarted == sleepsBefore + 1 })
    await fixture.clock.advance(by: AIQuotaModel.editDebounce)
    // The debounced poll finds the announced limit still in force and sleeps again without
    // fetching: that second sleep is the proof that nothing was requested.
    #expect(await fixture.clock.wait { fixture.clock.sleepsStarted == sleepsBefore + 2 })
    #expect(provider.callCount == 1)

    await fixture.clock.advance(by: 1800)
    try await waitUntil { provider.callCount == 2 }
  }

  @Test func aRateLimitWithoutAnEndAlsoHoldsBackRefresh() async throws {
    let provider = ScriptedQuotaProvider(
      .claude, [.failure(.rateLimited(until: nil)), .success(quotaReading(.claude, [10]))])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await fixture.waitForPoll(provider, call: 1)
    model.refresh()
    await settle()
    #expect(provider.callCount == 1)
    await fixture.clock.advance(by: 901)
    try await waitUntil { provider.callCount == 2 }
  }

  @Test func finishingATextFieldWaitsForThePauseButAToggleStartsAtOnce() async throws {
    var configuration = quotaConfiguration(copilot: true)
    configuration.copilot.username = ""
    let provider = ScriptedQuotaProvider(.copilot, percent: 10)
    let fixture = try AIQuotaFixture(configuration: configuration, providers: [provider])
    let model = try #require(fixture.model)
    await settle()
    #expect(provider.callCount == 0)

    model.configuration.copilot.username = "octocat"
    await settle()
    #expect(provider.callCount == 0)
    await fixture.clock.advance(by: AIQuotaModel.editDebounce)
    try await waitUntil { provider.callCount == 1 }

    // Turning a complete provider on needs no pause.
    model.configuration.copilot.isEnabled = false
    await settle()
    model.configuration.copilot.isEnabled = true
    try await waitUntil { provider.callCount == 2 }
  }

  @Test func settingsEditsDoNotLeaveASpinnerBehind() async throws {
    let gated = GatedQuotaProvider()
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [gated])
    let model = try #require(fixture.model)
    try await waitUntil { gated.startedCount == 1 }
    #expect(model.state(of: .claude).status == .loading)

    model.configuration.claude.monthlyBudgetUSD = 500
    await settle()
    // The request that was cancelled is gone; the new one has not started yet.
    #expect(model.state(of: .claude).status != .loading)
  }
}
