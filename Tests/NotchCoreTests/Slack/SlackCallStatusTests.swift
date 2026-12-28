import Foundation
import NotchCore
import NotchPluginSDK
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
}
