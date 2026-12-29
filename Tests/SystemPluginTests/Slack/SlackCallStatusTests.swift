import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginSlack

@MainActor
private func settled(_ model: SlackModel) async throws {
  try await waitUntil { !model.isBusy }
  await settle()
}

struct SlackCallStatusTests {
  @MainActor
  @Test func offByDefaultAndNeverReadsTheSignal() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(call: call)
    await settle()
    call.isInCall = true
    await settle()
    #expect(call.reads == 0, "the signal is not even looked at")
    #expect(fixture.fake?.requestCount == 0)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @MainActor
  @Test func aCallSetsTheStatusAndTheEndOfTheCallClearsIt() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    await settle()
    #expect(fake.requestCount == 0, "no call, no request")

    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)
    let first = try #require(model.configuration.presets.first)
    #expect(fake.statuses[0].text == first.text)
    #expect(fake.statuses[0].emoji == first.emoji)
    #expect(fake.statuses[0].expiresAt != nil, "a preset with a duration ends by itself")

    call.isInCall = false
    try await waitUntil { fake.statuses.count == 2 }
    #expect(fake.statuses[1] == .cleared)
    // No polling, no timer: only the observation.
    #expect(fake.mentionCalls == 0)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(!model.isPolling)
  }

  @MainActor
  @Test func theChosenPresetIsUsed() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    let chosen = try #require(model.configuration.presets.first { $0.name == "In a call" })
    model.configuration.callPresetID = chosen.id

    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    #expect(fake.statuses[0].emoji == ":telephone_receiver:")
  }

  @MainActor
  @Test func aCallThatEndsBeforeSlackAnsweredStillClears() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    call.isInCall = true
    await settle()
    call.isInCall = false
    try await waitUntil { fake.statuses.count == 2 }
    #expect(fake.statuses[0] != .cleared)
    #expect(fake.statuses[1] == .cleared, "in this order")
  }

  @MainActor
  @Test func aStatusTheUserSetDuringACallIsNotClearedAtTheEnd() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)

    model.apply(SlackStatusPreset(name: "Mine", text: "Mine", emoji: ":x:"))
    try await settled(model)
    #expect(fake.statuses.count == 2)

    call.isInCall = false
    await settle()
    #expect(fake.statuses.count == 2, "what the user chose stays")
  }

  @MainActor
  @Test func aFailedStartDoesNotClearAnythingLater() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    fake.set { $0.statusError = .network }
    call.isInCall = true
    try await waitUntil { model.notice == SlackError.network.description }
    try await settled(model)

    fake.set { $0.statusError = nil }
    call.isInCall = false
    await settle()
    #expect(fake.statuses.isEmpty)
  }

  @MainActor
  @Test func withoutADetectorNothingHappens() async throws {
    let call = SlackFakeCall()
    call.isInCall = nil
    let fixture = try SlackFixture(callStatus: true, call: call)
    await settle()
    #expect(fixture.fake?.requestCount == 0)
  }

  @MainActor
  @Test func aCallAlreadyOnWhenTheFeatureIsSwitchedOnSetsTheStatus() async throws {
    let call = SlackFakeCall()
    call.isInCall = true
    let fixture = try SlackFixture(call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    await settle()
    #expect(fake.requestCount == 0)

    model.configuration.callStatusEnabled = true
    try await waitUntil { fake.statuses.count == 1 }
    #expect(model.configuration.callPresetID == model.configuration.presets.first?.id)
  }

  @MainActor
  @Test func switchingItOffStopsWatching() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    await settle()
    model.configuration.callStatusEnabled = false
    await settle()
    let reads = call.reads
    call.isInCall = true
    await settle()
    #expect(fake.requestCount == 0)
    #expect(call.reads == reads)
  }

  @MainActor
  @Test func withoutATokenThereIsNothingToDo() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(hasToken: false, callStatus: true, call: call)
    await settle()
    call.isInCall = true
    await settle()
    #expect(fixture.fake?.requestCount == 0)
    #expect(call.reads == 0)
  }

  @MainActor
  @Test func aRejectedTokenStopsTheAutomation() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    fake.set { $0.statusError = .unauthorized }
    call.isInCall = true
    try await waitUntil { model.status == .failed(SlackError.unauthorized.description) }
    try await settled(model)

    fake.set { $0.statusError = nil }
    call.isInCall = false
    await settle()
    call.isInCall = true
    await settle()
    #expect(fake.statuses.isEmpty, "halted until the user fixes the token")
  }

  @MainActor
  @Test func aRemovedPresetIsForgotten() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let model = try #require(fixture.model)
    let first = try #require(model.configuration.presets.first)
    model.configuration.presets.removeAll { $0.id == first.id }
    #expect(model.configuration.callPresetID == model.configuration.presets.first?.id)
    model.configuration.presets = []
    #expect(model.configuration.callPresetID == nil)

    call.isInCall = true
    await settle()
    #expect(fixture.fake?.requestCount == 0)
    #expect(model.notice?.contains("Choose a status") == true)
  }

  @MainActor
  @Test func disablingThePluginIgnoresLaterCallChanges() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    await settle()
    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await settle()
    call.isInCall = true
    await settle()
    #expect(fixture.fake?.requestCount == 0)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @MainActor
  @Test func theSettingsSurviveTheStore() async throws {
    let fixture = try SlackFixture(callStatus: true)
    let stored = try #require(
      fixture.store.value(SlackConfiguration.self, forKey: SlackFixture.configurationKey))
    #expect(stored.callStatusEnabled)
    #expect(stored.callPresetID == stored.presets.first?.id)
    let old = try JSONDecoder().decode(
      SlackConfiguration.self, from: Data(#"{"hasToken":true}"#.utf8))
    #expect(!old.callStatusEnabled)
    #expect(old.callPresetID == nil)
  }

  // MARK: Convergence

  @MainActor
  @Test func aStartThatFailsAndACallThatEndsMeanwhileNeverClearsAnything() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    let gate = SlackGate()
    fake.set {
      $0.statusGate = gate
      $0.statusError = .network
    }

    call.isInCall = true
    try await waitUntil { gate.waiting == 1 }
    call.isInCall = false
    await settle()
    gate.open()
    try await settled(model)

    #expect(fake.statuses.isEmpty, "nothing was set, so nothing is cleared")
    #expect(fake.read(\.tokens).count == 1)
  }

  @MainActor
  @Test func aCallThatEndsBeforeTheStartWasConfirmedClearsAfterwards() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    let gate = SlackGate()
    fake.set { $0.statusGate = gate }

    call.isInCall = true
    try await waitUntil { gate.waiting == 1 }
    call.isInCall = false
    await settle()
    gate.open()
    try await waitUntil { fake.statuses.count == 2 }
    try await settled(model)
    #expect(fake.statuses[1] == .cleared)
  }

  @MainActor
  @Test func aTokenSavedDuringACallStartsTheStatusOnceItIsSaved() async throws {
    let call = SlackFakeCall()
    call.isInCall = true
    let fixture = try SlackFixture(hasToken: false, callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    await settle()
    #expect(fake.requestCount == 0)

    #expect(model.saveToken(slackToken))
    try await waitUntil { fake.statuses.count == 1 }
    #expect(model.configuration.hasToken)
  }

  @MainActor
  @Test func aStartRefusedByAPauseIsSentWhenThePauseEnds() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [
        .failure(.rateLimited(until: Date(timeIntervalSinceReferenceDate: 90))), .success([]),
      ]), callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    model.tabDidAppear()
    try await waitUntil { model.status != .idle && model.status != .loading }
    await settle()

    call.isInCall = true
    await settle()
    #expect(fake.statuses.isEmpty, "Slack asked for a pause")

    // No Refresh, no other event: the one waiting task sends it when the pause is over.
    await fixture.clock.advance(by: 91)
    try await waitUntil { fake.statuses.count == 1 }
  }

  @MainActor
  @Test func aClearRefusedByAPauseIsSentWhenThePauseEnds() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [
        .failure(.rateLimited(until: Date(timeIntervalSinceReferenceDate: 120))), .success([]),
      ]), callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)

    model.tabDidAppear()
    try await waitUntil { model.status != .idle && model.status != .loading }
    await settle()
    call.isInCall = false
    await settle()
    #expect(fake.statuses.count == 1)

    await fixture.clock.advance(by: 121)
    try await waitUntil { fake.statuses.count == 2 }
    #expect(fake.statuses[1] == .cleared)
  }

  @MainActor
  @Test func aRateLimitedCallRequestWaitsForThePauseAndDoesNotLoop() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    fake.set { $0.statusError = .rateLimited(until: Date(timeIntervalSinceReferenceDate: 60)) }
    call.isInCall = true
    try await waitUntil { model.notice == SlackError.rateLimited(until: nil).description }
    try await settled(model)
    #expect(fake.read(\.tokens).count == 1)
    #expect(fixture.clock.sleeperCount == 1, "the single waiting task")

    fake.set { $0.statusError = nil }
    await fixture.clock.advance(by: 30)
    #expect(fake.statuses.isEmpty)
    await fixture.clock.advance(by: 31)
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)
    #expect(fixture.clock.sleeperCount == 0, "nothing is left armed")
  }

  @MainActor
  @Test func theWaitingTaskIsGoneWhenThePluginStopsOrTheCallChanges() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [
        .failure(.rateLimited(until: Date(timeIntervalSinceReferenceDate: 600)))
      ]), callStatus: true, call: call)
    let model = try #require(fixture.model)
    model.tabDidAppear()
    try await waitUntil { model.status != .idle && model.status != .loading }
    await settle()
    call.isInCall = true
    await settle()
    #expect(fixture.clock.sleeperCount >= 1)

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await settle()
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.fake?.statuses.isEmpty == true)
  }

  @MainActor
  @Test func aPollThatHaltsForAnotherReasonDoesNotBlockTheCallStatus() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [.failure(.missingScope)]), callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    model.tabDidAppear()
    try await waitUntil { model.status == .failed(SlackError.missingScope.description) }
    await settle()
    #expect(!model.isPolling)

    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)
    call.isInCall = false
    try await waitUntil { fake.statuses.count == 2 }
    #expect(fake.statuses[1] == .cleared)
  }

  @MainActor
  @Test func aTokenRejectedByTheMentionPollStopsTheCallStatus() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [.failure(.unauthorized)]), callStatus: true, call: call)
    let model = try #require(fixture.model)
    model.tabDidAppear()
    try await waitUntil { model.status == .failed(SlackError.unauthorized.description) }
    await settle()
    call.isInCall = true
    await settle()
    #expect(fixture.fake?.statuses.isEmpty == true)
  }

  @MainActor
  @Test func aUserClickWhileACallRequestIsInFlightSaysSoInsteadOfVanishing() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    let gate = SlackGate()
    fake.set { $0.statusGate = gate }
    call.isInCall = true
    try await waitUntil { gate.waiting == 1 }

    model.clearStatus()
    #expect(model.notice?.contains("still running") == true)
    gate.open()
    try await settled(model)
    #expect(fake.statuses.count == 1, "only the call's request ran")
  }

  @MainActor
  @Test func switchingTheFeatureOffMidCallClearsTheStatus() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)

    model.configuration.callStatusEnabled = false
    try await waitUntil { fake.statuses.count == 2 }
    #expect(fake.statuses[1] == .cleared)
  }

  @MainActor
  @Test func removingTheTokenMidCallSendsNothingAndAStaleFlagDoesNotSurvive() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)

    model.removeToken()
    try await waitUntil { !model.configuration.hasToken }
    call.isInCall = false
    await settle()
    #expect(fake.statuses.count == 1)

    // A new account later on: the end of a call must not clear what this plugin never set.
    #expect(model.saveToken(slackToken))
    try await waitUntil { model.configuration.hasToken }
    await settle()
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 2 }
    try await settled(model)
    call.isInCall = false
    try await waitUntil { fake.statuses.count == 3 }
    #expect(fake.statuses[2] == .cleared)
  }

  @MainActor
  @Test func aStatusTheUserChoseDuringACallIsNotReplacedWhileItLasts() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)
    model.clearStatus()
    try await settled(model)
    #expect(fake.statuses.count == 2)

    // Other things change while the call goes on: the user's choice stays.
    model.configuration.presets.append(SlackStatusPreset(name: "More", text: "More", emoji: ":x:"))
    model.refresh()
    await settle()
    #expect(fake.statuses.count == 2)

    // The next call is the plugin's again.
    call.isInCall = false
    await settle()
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 3 }
  }

  @MainActor
  @Test func aFailedRequestDoesNotRetryByItself() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    fake.set { $0.statusError = .network }
    call.isInCall = true
    try await waitUntil { model.notice == SlackError.network.description }
    try await settled(model)
    await fixture.clock.advance(by: 3_600)
    let attempts = fake.read(\.tokens).count
    #expect(attempts == 1, "no loop")

    // Refresh is the user asking again.
    fake.set { $0.statusError = nil }
    model.refresh()
    try await waitUntil { fake.statuses.count == 1 }
  }

  // MARK: Review follow-ups

  @MainActor
  @Test func aRetryAfterOfZeroCannotBecomeARequestLoop() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    // Slack says "now": the plugin still waits a second.
    fake.set { $0.statusError = .rateLimited(until: Date(timeIntervalSinceReferenceDate: 0)) }
    call.isInCall = true
    try await waitUntil { fake.read(\.tokens).count == 1 }
    try await settled(model)
    await settle()
    #expect(fake.read(\.tokens).count == 1, "no immediate second request")
    #expect(fixture.clock.sleeperCount == 1)

    // Slack keeps saying 429: a few tries, then the request is left for the user.
    for _ in 0..<12 {
      await fixture.clock.advance(by: 2)
      await settle()
    }
    #expect(fake.read(\.tokens).count == 1 + SlackModel.maximumCallRateLimits)
    #expect(fixture.clock.sleeperCount == 0, "nothing left armed")
  }

  @MainActor
  @Test func theSameTokenSavedAgainKeepsOwnershipOfTheCallStatus() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)
    // The token was read for the status, so the model knows it.
    #expect(model.saveToken(slackToken))
    try await waitUntil { model.notice == "The token is saved in the Keychain." }
    await settle()

    call.isInCall = false
    try await waitUntil { fake.statuses.count == 2 }
    #expect(fake.statuses[1] == .cleared)
  }

  @MainActor
  @Test func anotherTokenIsTreatedAsAnotherAccountOfTheSameCall() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)

    let other = "xoxp-9876543210-ANOTHERACCOUNT-fedcba"
    #expect(model.saveToken(other))
    // The old claim on the status is dropped; the call is still on, so the new account gets
    // the call status, and the clear that follows is for a status set under the new token.
    try await waitUntil { fake.statuses.count == 2 }
    try await settled(model)
    call.isInCall = false
    try await waitUntil { fake.statuses.count == 3 }
    #expect(fake.statuses[2] == .cleared)
    #expect(fake.read(\.tokens).suffix(2).allSatisfy { $0 == other })
  }

  @MainActor
  @Test func aStatusChosenForTheOldAccountDoesNotBlockTheNewOne() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    call.isInCall = true
    try await waitUntil { fake.statuses.count == 1 }
    try await settled(model)
    model.clearStatus()
    try await settled(model)
    #expect(fake.statuses.count == 2)

    #expect(model.saveToken("xoxp-9876543210-ANOTHERACCOUNT-fedcba"))
    try await waitUntil { fake.statuses.count == 3 }
    #expect(fake.statuses[2] != .cleared, "the new account gets the call status")
  }

  @MainActor
  @Test func refreshGivesARateLimitedCallRequestItsRetriesBack() async throws {
    let call = SlackFakeCall()
    let fixture = try SlackFixture(callStatus: true, call: call)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    fake.set { $0.statusError = .rateLimited(until: Date(timeIntervalSinceReferenceDate: 0)) }
    call.isInCall = true
    try await waitUntil { fake.read(\.tokens).count == 1 }
    for _ in 0..<12 {
      await fixture.clock.advance(by: 2)
      await settle()
    }
    #expect(fake.read(\.tokens).count == 1 + SlackModel.maximumCallRateLimits)

    fake.set { $0.statusError = nil }
    model.refresh()
    try await waitUntil { fake.statuses.count == 1 }
  }
}
