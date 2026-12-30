import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import Testing

@testable import PluginAIQuota

/// The fake clock starts here, whatever the real date is.
private let clockStart = Date(timeIntervalSinceReferenceDate: 0)

@MainActor
private func loaded(_ model: AIQuotaModel, _ provider: QuotaProviderID) async throws {
  try await waitUntil { model.state(of: provider).reading != nil }
  await settle()
}

@MainActor
struct AIQuotaModelLifecycleTests {
  @Test func nothingConfiguredMeansNoWork() async throws {
    let fixture = try AIQuotaFixture()
    await settle()

    #expect(fixture.probe.creations.isEmpty)
    #expect(await fixture.memoryKeychain?.accessCount == 0)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(QuotaProviderID.allCases.allSatisfy { fixture.model?.isPolling($0) == false })
    #expect(fixture.activity() == nil)
  }

  @Test func aProviderThatIsEnabledButIncompleteDoesNothing() async throws {
    var configuration = quotaConfiguration(claude: true)
    configuration.claude.hasCredential = false
    let fixture = try AIQuotaFixture(configuration: configuration)
    await settle()

    #expect(fixture.probe.creations.isEmpty)
    #expect(await fixture.memoryKeychain?.accessCount == 0)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func switchingOnAnIncompleteProviderStillDoesNothing() async throws {
    let fixture = try AIQuotaFixture()
    let model = try #require(fixture.model)
    model.configuration.claude.isEnabled = true
    model.configuration.codex.isEnabled = true
    await settle()

    #expect(fixture.probe.creations.isEmpty)
    #expect(await fixture.memoryKeychain?.accessCount == 0)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func unsupportedProvidersNeverPoll() async throws {
    let fixture = try AIQuotaFixture(configuration: quotaConfiguration(claude: true, codex: true))
    await settle()
    let model = try #require(fixture.model)
    #expect(!model.isPolling(.cursor))
    #expect(!model.isPolling(.gemini))
    #expect(!fixture.probe.creations.contains { $0.provider == .cursor || $0.provider == .gemini })
  }

  @Test func aConfiguredProviderPollsAtOnceThenWaitsForTheInterval() async throws {
    let provider = ScriptedQuotaProvider(.claude, percent: 40)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)

    #expect(provider.callCount == 1)
    #expect(model.state(of: .claude).reading?.windows.first?.percent == 40)
    #expect(fixture.probe.creations == [.init(provider: .claude, credential: quotaSecret)])
    #expect(fixture.clock.sleeperCount == 1)
    #expect(model.isPolling(.claude))

    await fixture.clock.advance(by: 299)
    #expect(provider.callCount == 1)
    await fixture.clock.advance(by: 1)
    try await waitUntil { provider.callCount == 2 }
    // The key was read once and the provider is kept.
    #expect(fixture.probe.creations.count == 1)
    #expect(await fixture.memoryKeychain?.accessCount == 1)
  }

  @Test func theKeychainIsAskedOnlyForProvidersThatNeedAKey() async throws {
    let provider = ScriptedQuotaProvider(.codex, percent: 10)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(codex: true), providers: [provider])
    try await loaded(try #require(fixture.model), .codex)

    #expect(fixture.probe.creations == [.init(provider: .codex, credential: nil)])
    #expect(await fixture.memoryKeychain?.accessCount == 0)
  }

  @Test func disablingAProviderStopsItAtOnce() async throws {
    let claude = ScriptedQuotaProvider(.claude, percent: 90)
    let copilot = ScriptedQuotaProvider(.copilot, percent: 10)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true, copilot: true), providers: [claude, copilot])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    try await loaded(model, .copilot)
    #expect(fixture.activity() != nil)
    #expect(fixture.clock.sleeperCount == 2)

    model.configuration.claude.isEnabled = false
    // The cancelled sleeper leaves the clock a main-actor hop later; wait for that event.
    #expect(await fixture.clock.waitForSleepers(1))

    #expect(!model.isPolling(.claude))
    #expect(model.isPolling(.copilot))
    #expect(fixture.clock.sleeperCount == 1)
    #expect(model.state(of: .claude).reading == nil)
    // Its warning goes with it.
    #expect(fixture.activity() == nil)
    await fixture.clock.advance(by: 3600)
    #expect(claude.callCount == 1)
  }

  @Test func disablingThePluginStopsEveryProviderAndRemovesTheActivity() async throws {
    let claude = ScriptedQuotaProvider(.claude, percent: 95)
    let codex = ScriptedQuotaProvider(.codex, percent: 5)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true, codex: true), providers: [claude, codex])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    try await loaded(model, .codex)
    #expect(fixture.activity() != nil)

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    #expect(await fixture.clock.waitForSleepers(0))

    #expect(fixture.model == nil)
    #expect(fixture.activity() == nil)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(!model.isPolling(.claude) && !model.isPolling(.codex))
    await fixture.clock.advance(by: 86_400)
    #expect(claude.callCount == 1 && codex.callCount == 1)
  }

  @Test func disablingThePluginCancelsARequestInFlight() async throws {
    let gated = GatedQuotaProvider()
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [gated])
    let model = try #require(fixture.model)
    try await waitUntil { gated.startedCount == 1 }

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    try await waitUntil { gated.cancelledCount == 1 }
    gated.release()
    await settle()

    #expect(gated.finishedCount == 0)
    #expect(model.state(of: .claude).reading == nil)
    #expect(fixture.activity() == nil)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.store.data(forKey: AIQuotaFixture.alertsKey) == nil)
  }

  @Test func aProviderThatIgnoresCancellationStillChangesNothingAfterTheStop() async throws {
    let gated = GatedQuotaProvider(percent: 99, honorsCancellation: false)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [gated])
    let model = try #require(fixture.model)
    try await waitUntil { gated.startedCount == 1 }

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    // The provider answers after the plugin is off, with a reading far above the threshold.
    try await waitUntil { gated.finishedCount == 1 }
    await settle()

    #expect(model.state(of: .claude).reading == nil)
    #expect(model.alerts.raisedKeys.isEmpty)
    #expect(fixture.activity() == nil)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.store.data(forKey: AIQuotaFixture.alertsKey) == nil)
  }

  @Test func disablingAProviderWhileItsRequestIsInFlightDropsTheLateAnswer() async throws {
    let gated = GatedQuotaProvider(percent: 99, honorsCancellation: false)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [gated])
    let model = try #require(fixture.model)
    try await waitUntil { gated.startedCount == 1 }

    model.configuration.claude.isEnabled = false
    try await waitUntil { gated.finishedCount == 1 }
    await settle()

    #expect(model.state(of: .claude).reading == nil)
    #expect(fixture.activity() == nil)
    #expect(!model.isPolling(.claude))
  }

  @Test func stoppingWhileTheKeychainIsBeingReadCreatesNoProvider() async throws {
    let keychain = GatedKeychain([quotaItem(.claude): quotaSecret])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), keychain: keychain,
      providers: [ScriptedQuotaProvider(.claude, percent: 99)])
    try await waitUntil { await keychain.readCount == 1 }

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await keychain.release()
    await settle()

    #expect(fixture.probe.creations.isEmpty)
    #expect(fixture.activity() == nil)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func refreshPollsEveryReadyProviderAgainAtOnce() async throws {
    let claude = ScriptedQuotaProvider(.claude, percent: 10)
    let codex = ScriptedQuotaProvider(.codex, percent: 10)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true, codex: true), providers: [claude, codex])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    try await loaded(model, .codex)

    let sleepsBefore = fixture.clock.sleepsStarted
    model.refresh()
    try await waitUntil { claude.callCount == 2 && codex.callCount == 2 }
    // Both new polls have to finish and go back to sleep, and the two old sleepers have to be
    // gone: only then is "one waiting task per provider" the final state. Counting the sleepers
    // right after the second fetch started would see either the old ones or none yet.
    #expect(
      await fixture.clock.wait {
        fixture.clock.sleepsStarted == sleepsBefore + 2 && fixture.clock.sleeperCount == 2
      })
    #expect(model.state(of: .claude).status == .loaded(at: fixture.clock.now))
    #expect(model.state(of: .codex).status == .loaded(at: fixture.clock.now))
  }

  @Test func refreshWithNothingSetUpSaysSoAndDoesNothing() async throws {
    let fixture = try AIQuotaFixture()
    let model = try #require(fixture.model)
    model.refresh()
    await settle()
    #expect(model.notice?.contains("Settings") == true)
    #expect(fixture.probe.creations.isEmpty)
  }

  @Test func settingsEditsRestartOnlyThatProviderAfterAPause() async throws {
    let claude = ScriptedQuotaProvider(.claude, percent: 10)
    let codex = ScriptedQuotaProvider(.codex, percent: 10)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true, codex: true), providers: [claude, codex])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    try await loaded(model, .codex)

    let sleepsBefore = fixture.clock.sleepsStarted
    model.configuration.claude.monthlyBudgetUSD = 250
    // The pause is a sleep of its own; advancing before it exists would not end it.
    #expect(await fixture.clock.wait { fixture.clock.sleepsStarted == sleepsBefore + 1 })
    // Typing causes no request per key: nothing happens until the pause is over.
    #expect(claude.callCount == 1)
    await fixture.clock.advance(by: AIQuotaModel.editDebounce)
    try await waitUntil { claude.callCount == 2 }
    #expect(codex.callCount == 1)
    #expect(fixture.probe.creations.filter { $0.provider == .claude }.count == 2)
  }

  @Test func changingTheIntervalRestartsPollingAfterAPause() async throws {
    let provider = ScriptedQuotaProvider(.claude, percent: 10)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)

    let sleepsBefore = fixture.clock.sleepsStarted
    model.configuration.refreshInterval = 900
    #expect(await fixture.clock.wait { fixture.clock.sleepsStarted == sleepsBefore + 1 })
    await fixture.clock.advance(by: AIQuotaModel.editDebounce)
    // The next wait starts only after this poll finished. Moving the clock before it exists
    // would stretch its deadline instead of counting towards it.
    try await fixture.waitForPoll(provider, call: 2)
    await fixture.clock.advance(by: 899)
    #expect(provider.callCount == 2)
    await fixture.clock.advance(by: 1)
    try await waitUntil { provider.callCount == 3 }
  }
}

@MainActor
struct AIQuotaModelFailureTests {
  @Test func oneBrokenProviderDoesNotHideTheOthers() async throws {
    let broken = ScriptedQuotaProvider(.claude, [.failure(.server(status: 500, message: "boom"))])
    let working = ScriptedQuotaProvider(.copilot, percent: 90)
    let codex = ScriptedQuotaProvider(.codex, percent: 20)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true, copilot: true, codex: true),
      providers: [broken, working, codex])
    let model = try #require(fixture.model)
    try await loaded(model, .copilot)
    try await loaded(model, .codex)
    try await waitUntil { model.state(of: .claude).status == .failed("boom") }

    #expect(model.state(of: .copilot).reading?.windows.first?.percent == 90)
    #expect(model.state(of: .codex).reading?.windows.first?.percent == 20)
    #expect(fixture.activity()?.content == .text("Copilot 90%"))
    // The failing one backs off; the others keep their normal rhythm.
    await fixture.clock.advance(by: 300)
    try await waitUntil { working.callCount == 2 && codex.callCount == 2 && broken.callCount == 2 }
  }

  @Test func aProviderThatCannotBeBuiltFailsAloneAndAsksForSetup() async throws {
    let working = ScriptedQuotaProvider(.codex, percent: 20)
    // No provider is registered for Claude, so the factory answers `nil` for it.
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true, codex: true), providers: [working])
    let model = try #require(fixture.model)
    try await loaded(model, .codex)
    try await waitUntil {
      model.state(of: .claude).status != .loading && model.state(of: .claude).status != .idle
    }

    #expect(
      model.state(of: .claude).status
        == .failed(QuotaError.notConfigured("this provider").description))
    #expect(!model.isPolling(.claude))
    #expect(model.isPolling(.codex))
  }

  @Test func unexpectedErrorsNeverShowTheirOwnText() async throws {
    let leak = LeakyProvider(id: .claude, leak: quotaSecret)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [leak])
    let model = try #require(fixture.model)
    try await waitUntil {
      model.state(of: .claude).status == .failed(QuotaError.network.description)
    }

    let shown = "\(model.state(of: .claude))"
    #expect(!shown.contains(quotaSecret))
    #expect(!shown.contains("api.example"))
  }

  @Test func rateLimitedProvidersWaitUntilTheServiceAnswersAgain() async throws {
    let until = clockStart.addingTimeInterval(1800)
    let provider = ScriptedQuotaProvider(
      .claude, [.failure(.rateLimited(until: until)), .success(quotaReading(.claude, [10]))])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    try await fixture.waitForPoll(provider, call: 1)

    await fixture.clock.advance(by: 1700)
    #expect(provider.callCount == 1)
    await fixture.clock.advance(by: 101)
    try await waitUntil { provider.callCount == 2 }
  }

  @Test func errorsBackOffExponentiallyAndRecoverToTheInterval() async throws {
    let provider = ScriptedQuotaProvider(
      .claude,
      [
        .failure(.network), .failure(.network), .success(quotaReading(.claude, [10])),
      ])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    try await fixture.waitForPoll(provider, call: 1)
    await fixture.clock.advance(by: 299)
    #expect(provider.callCount == 1)
    await fixture.clock.advance(by: 1)
    try await fixture.waitForPoll(provider, call: 2)
    // The second failure doubles the wait.
    await fixture.clock.advance(by: 599)
    #expect(provider.callCount == 2)
    await fixture.clock.advance(by: 1)
    try await fixture.waitForPoll(provider, call: 3)
    // A success returns to the normal interval.
    await fixture.clock.advance(by: 300)
    try await waitUntil { provider.callCount == 4 }
  }

  @Test func aRejectedKeyStopsPollingClearsWhatWasShownAndRefreshRetries() async throws {
    let provider = ScriptedQuotaProvider(
      .claude,
      [.success(quotaReading(.claude, [95])), .failure(.unauthorized), .failure(.unauthorized)])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    #expect(fixture.activity() != nil)

    await fixture.clock.advance(by: 300)
    try await waitUntil {
      model.state(of: .claude).status == .failed(QuotaError.unauthorized.description)
    }
    await settle()

    #expect(model.state(of: .claude).reading == nil)
    #expect(fixture.activity() == nil)
    #expect(!model.isPolling(.claude))
    #expect(fixture.clock.sleeperCount == 0)
    await fixture.clock.advance(by: 86_400)
    #expect(provider.callCount == 2)

    model.refresh()
    try await waitUntil { provider.callCount == 3 }
  }

  @Test func aRefusedKeychainStopsPollingWithoutAskingAgain() async throws {
    let provider = ScriptedQuotaProvider(.claude, percent: 10)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), keychain: RefusingKeychain(),
      providers: [provider])
    let model = try #require(fixture.model)
    try await waitUntil {
      model.state(of: .claude).status == .failed(QuotaError.keychain.description)
    }
    await settle()

    #expect(provider.callCount == 0)
    #expect(fixture.probe.creations.isEmpty)
    #expect(!model.isPolling(.claude))
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func aKeyMissingFromTheKeychainAsksTheUserToSaveOne() async throws {
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), keychain: InMemoryKeychain([:]),
      providers: [ScriptedQuotaProvider(.claude, percent: 10)])
    let model = try #require(fixture.model)
    try await waitUntil {
      model.state(of: .claude).status == .failed(QuotaError.missingCredential.description)
    }
    #expect(!model.isPolling(.claude))
  }
}

@MainActor
struct AIQuotaModelWarningTests {
  private func script(_ percents: [Int]) -> ScriptedQuotaProvider {
    ScriptedQuotaProvider(.claude, percents.map { .success(quotaReading(.claude, [$0])) })
  }

  @Test func belowTheThresholdThereIsNothingInTheNotch() async throws {
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [script([50])])
    try await loaded(try #require(fixture.model), .claude)
    #expect(fixture.activity() == nil)
  }

  @Test func aCrossingRaisesOneWarningUntilTheUserHasSeenIt() async throws {
    let provider = script([85, 86, 87])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    #expect(fixture.activity()?.content == .text("Claude 85%"))
    #expect(model.isRaised(.claude, window: "month"))

    model.acknowledgeAlerts()
    #expect(fixture.activity() == nil)
    // Still high on the next polls, but it is the same crossing: no new warning.
    for call in 2...3 {
      await fixture.clock.advance(by: 300)
      try await fixture.waitForPoll(provider, call: call)
      #expect(fixture.activity() == nil)
      #expect(model.isRaised(.claude, window: "month"))
    }
  }

  @Test func fallingBelowTheBandAndCrossingAgainRaisesAgain() async throws {
    let provider = script([85, 70, 90])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    model.acknowledgeAlerts()
    #expect(fixture.activity() == nil)

    await fixture.clock.advance(by: 300)
    try await fixture.waitForPoll(provider, call: 2)
    #expect(!model.isRaised(.claude, window: "month"))
    await fixture.clock.advance(by: 300)
    try await fixture.waitForPoll(provider, call: 3)
    #expect(fixture.activity()?.content == .text("Claude 90%"))
  }

  @Test func aFailedPollNeitherRaisesNorClearsAWarning() async throws {
    let provider = ScriptedQuotaProvider(
      .claude, [.success(quotaReading(.claude, [90])), .failure(.network)])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    await fixture.clock.advance(by: 300)
    try await fixture.waitForPoll(provider, call: 2)

    #expect(model.state(of: .claude).status == .failed(QuotaError.network.description))
    #expect(model.state(of: .claude).reading != nil)
    #expect(model.isRaised(.claude, window: "month"))
    #expect(fixture.activity() != nil)
  }

  @Test func changingTheThresholdIsJudgedWithoutAnyRequest() async throws {
    let provider = script([70])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    #expect(fixture.activity() == nil)

    model.configuration.warningThreshold = 60
    #expect(fixture.activity()?.content == .text("Claude 70%"))
    #expect(provider.callCount == 1)
    model.configuration.warningThreshold = 90
    #expect(fixture.activity() == nil)
    #expect(provider.callCount == 1)
  }

  @Test func theMonthRollingOverRaisesTheWarningAgain() async throws {
    let december = clockStart.addingTimeInterval(20 * 86_400)
    let january = december.addingTimeInterval(31 * 86_400)
    func reading(_ end: Date) -> QuotaReading {
      QuotaReading(
        windows: [QuotaWindow(id: "month", label: "m", usedFraction: 0.9, resetsAt: end)],
        fetchedAt: clockStart)
    }
    let provider = ScriptedQuotaProvider(
      .claude, [.success(reading(december)), .success(reading(january))])
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    model.acknowledgeAlerts()
    #expect(fixture.activity() == nil)

    await fixture.clock.advance(by: 300)
    try await fixture.waitForPoll(provider, call: 2)
    // Usage never dipped below the band, but it is a new month.
    #expect(fixture.activity()?.content == .text("Claude 90%"))
  }

  @Test func warningsFromSeveralProvidersShareOneActivity() async throws {
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true, copilot: true, codex: true),
      providers: [
        ScriptedQuotaProvider(.claude, percent: 85), ScriptedQuotaProvider(.copilot, percent: 95),
        ScriptedQuotaProvider(.codex, percent: 10),
      ])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    try await loaded(model, .copilot)
    try await loaded(model, .codex)
    #expect(fixture.activity()?.content == .text("Copilot 95% +1"))
    #expect(fixture.hub.activities.ranked.count == 1)
  }

  @Test func theAcknowledgementAndTheWarningSurviveARestart() async throws {
    let store = InMemoryStore()
    let first = try AIQuotaFixture(
      store: store, configuration: quotaConfiguration(claude: true), providers: [script([90])])
    let model = try #require(first.model)
    try await loaded(model, .claude)
    model.acknowledgeAlerts()
    first.hub.plugins.shutDown()

    // After the restart the same crossing is not announced again.
    let second = try AIQuotaFixture(store: store, providers: [script([92])])
    let restored = try #require(second.model)
    try await loaded(restored, .claude)
    #expect(restored.isRaised(.claude, window: "month"))
    #expect(second.activity() == nil)
  }
}

@MainActor
struct AIQuotaModelCredentialTests {
  private func unconfigured() -> AIQuotaConfiguration {
    var configuration = quotaConfiguration(claude: true)
    configuration.claude.hasCredential = false
    return configuration
  }

  @Test func savingAKeyStoresItOnlyInTheKeychainAndStartsPolling() async throws {
    let provider = ScriptedQuotaProvider(.claude, percent: 10)
    let fixture = try AIQuotaFixture(
      configuration: unconfigured(), keychain: InMemoryKeychain([:]), providers: [provider])
    let model = try #require(fixture.model)
    model.saveCredential("  sk-ant-admin01-NEWKEY \n", for: .claude)
    try await waitUntil { fixture.probe.creations.count == 1 }
    await settle()

    let keychain = try #require(fixture.keychain as? InMemoryKeychain)
    #expect(await keychain.secrets[quotaItem(.claude)] == "sk-ant-admin01-NEWKEY")
    #expect(model.configuration.claude.hasCredential)
    #expect(
      fixture.probe.creations == [.init(provider: .claude, credential: "sk-ant-admin01-NEWKEY")])
    #expect(model.notice == "The key is saved in the Keychain.")
    #expect(model.notice?.contains("NEWKEY") != true)
    for data in fixture.store.storage.values {
      #expect(!String(decoding: data, as: UTF8.self).contains("NEWKEY"))
    }
  }

  @Test func savingAnotherKeyWhileConnectedRestartsPollingWithIt() async throws {
    let provider = ScriptedQuotaProvider(.claude, percent: 10)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)

    model.saveCredential("sk-ant-admin01-SECOND", for: .claude)
    try await waitUntil { fixture.probe.creations.count == 2 }
    await settle()

    #expect(fixture.probe.creations.map(\.credential) == [quotaSecret, "sk-ant-admin01-SECOND"])
    // The old poll is gone: exactly one task waits for the next interval.
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test(arguments: [
    "", " \n\t ", "key with space", "key\nline", "k\u{00E9}y", "Authorization: Bearer x",
  ])
  func textThatIsNotAHeaderSafeKeyIsRejected(_ text: String) async throws {
    let fixture = try AIQuotaFixture(configuration: unconfigured(), keychain: InMemoryKeychain([:]))
    let model = try #require(fixture.model)
    model.saveCredential(text, for: .claude)
    await settle()

    let keychain = try #require(fixture.keychain as? InMemoryKeychain)
    #expect(await keychain.accessCount == 0)
    #expect(!model.configuration.claude.hasCredential)
  }

  @Test func providersWithoutAKeyIgnoreSaveAndRemove() async throws {
    let fixture = try AIQuotaFixture(keychain: InMemoryKeychain([:]))
    let model = try #require(fixture.model)
    model.saveCredential("abc", for: .codex)
    model.removeCredential(for: .cursor)
    await settle()
    let keychain = try #require(fixture.keychain as? InMemoryKeychain)
    #expect(await keychain.accessCount == 0)
  }

  @Test func removingTheKeyStopsPollingAndClearsTheData() async throws {
    let provider = ScriptedQuotaProvider(.claude, percent: 95)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true), providers: [provider])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    #expect(fixture.activity() != nil)

    model.removeCredential(for: .claude)
    try await waitUntil { !model.configuration.claude.hasCredential }
    await settle()

    let keychain = try #require(fixture.keychain as? InMemoryKeychain)
    #expect(await keychain.secrets[quotaItem(.claude)] == nil)
    #expect(!model.isPolling(.claude))
    #expect(model.state(of: .claude).reading == nil)
    #expect(fixture.activity() == nil)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func theKeyIsNeverWrittenToPreferences() async throws {
    let provider = ScriptedQuotaProvider(.claude, percent: 95)
    let fixture = try AIQuotaFixture(
      configuration: quotaConfiguration(claude: true, copilot: true),
      providers: [provider, ScriptedQuotaProvider(.copilot, percent: 10)])
    let model = try #require(fixture.model)
    try await loaded(model, .claude)
    model.configuration.claude.monthlyBudgetUSD = 300
    await settle()

    #expect(!fixture.store.storage.isEmpty)
    for data in fixture.store.storage.values {
      #expect(!String(decoding: data, as: UTF8.self).contains(quotaSecret))
    }
  }

  @Test func aKeychainThatRefusesTheSaveLeavesTheConfigurationAlone() async throws {
    let fixture = try AIQuotaFixture(configuration: unconfigured(), keychain: RefusingKeychain())
    let model = try #require(fixture.model)
    model.saveCredential("sk-ant-admin01-NEWKEY", for: .claude)
    try await waitUntil { model.notice != nil }

    #expect(!model.configuration.claude.hasCredential)
    #expect(model.notice == KeychainError.system(status: -128).description)
    #expect(model.notice?.contains("NEWKEY") != true)
    #expect(fixture.probe.creations.isEmpty)
  }
}

@MainActor
struct AIQuotaPluginTests {
  @Test func theManifestIsDisabledByDefaultAndDeclaresOnlyTheKeychain() {
    let manifest = AIQuotaPlugin.manifest
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .devHub)
    #expect(manifest.permissions == [.keychain])
    #expect(manifest.id == PluginID("dev.notchrig.aiquota"))
    #expect(manifest.category == .developer)
  }

  @Test func aFreshInstallStartsWithoutTouchingAnything() async throws {
    let fixture = try AIQuotaFixture()
    await settle()

    #expect(fixture.model != nil)
    #expect(fixture.probe.creations.isEmpty)
    #expect(await fixture.memoryKeychain?.accessCount == 0)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.hub.activities.ranked.isEmpty)
    // Opening the plugin once must not persist any plugin state or create work either.
    #expect(fixture.store.storage.keys.filter { $0 != "core.settings" }.isEmpty)
  }

  @Test func configurationSurvivesARestart() async throws {
    let store = InMemoryStore()
    let first = try AIQuotaFixture(store: store)
    let model = try #require(first.model)
    model.configuration.warningThreshold = 65
    model.configuration.codex.isEnabled = true
    model.configuration.codex.logDirectory = "/Users/me/.codex/sessions"
    first.hub.plugins.shutDown()

    let second = try AIQuotaFixture(
      store: store, providers: [ScriptedQuotaProvider(.codex, percent: 1)])
    let restored = try #require(second.model).configuration
    #expect(restored.warningThreshold == 65)
    #expect(restored.codex.logDirectory == "/Users/me/.codex/sessions")
    try await waitUntil { second.probe.creations.count == 1 }
  }
}
