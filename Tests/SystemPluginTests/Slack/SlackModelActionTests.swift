import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import Testing

@testable import PluginSlack

@MainActor
private func finished(_ model: SlackModel) async throws {
  try await waitUntil { !model.isBusy }
  await settle()
}

struct SlackModelTokenTests {
  @MainActor
  @Test func aValidTokenIsStoredInTheKeychainAndNothingIsSentYet() async throws {
    let fixture = try SlackFixture(hasToken: false)
    let model = try #require(fixture.model)

    #expect(model.saveToken("  \(slackToken)\n"))
    try await waitUntil { model.configuration.hasToken }
    await settle()

    #expect(await fixture.storedToken == slackToken, "trimmed, and only in the Keychain")
    #expect(model.notice == "The token is saved in the Keychain.")
    #expect(!fixture.storedText.contains("xoxp"))
    #expect(fixture.fake?.requestCount == 0, "saving a token does not call Slack")
    #expect(fixture.clock.sleeperCount == 0)
    #expect(!model.isPolling)

    // Opening the tab does.
    model.tabDidAppear()
    try await waitUntil { fixture.fake?.mentionCalls == 1 }
    #expect(fixture.fake?.read(\.tokens).first == slackToken)
  }

  @MainActor
  @Test func tokensThatAreNotUserTokensAreRefusedWithoutTouchingTheKeychain() async throws {
    let fixture = try SlackFixture(hasToken: false)
    let model = try #require(fixture.model)
    for bad in ["", "xoxb-1234567890-SECRETSECRET", "hello world", "xapp-1-A0123456789-SECRET"] {
      #expect(!model.saveToken(bad))
      #expect(model.notice?.contains("SECRET") != true)
    }
    await settle()
    #expect(await fixture.keychainAccesses == 0)
    #expect(!model.configuration.hasToken)
  }

  @MainActor
  @Test func aRefusedKeychainWriteKeepsTheStateAndSaysSo() async throws {
    let fixture = try SlackFixture(hasToken: false, keychain: SlackRefusingKeychain())
    let model = try #require(fixture.model)
    #expect(model.saveToken(slackToken))
    try await waitUntil { model.notice != nil }
    #expect(!model.configuration.hasToken)
    #expect(model.notice?.contains("xoxp") == false)
  }

  @MainActor
  @Test func removingTheTokenForgetsEverything() async throws {
    let fixture = try SlackFixture(
      alerts: true, seen: 978_307_000,
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190)]))
    let model = try #require(fixture.model)
    try await waitUntil { fixture.fake?.mentionCalls == 1 }
    await settle()
    #expect(fixture.activity != nil)

    model.removeToken()
    try await waitUntil { !model.configuration.hasToken }
    await settle()

    #expect(await fixture.storedToken == nil)
    #expect(model.mentions.isEmpty)
    #expect(model.unreadCount == 0)
    #expect(fixture.activity == nil)
    #expect(!model.isPolling)
    #expect(fixture.clock.sleeperCount == 0)
    let seen = try #require(fixture.store.value(SlackSeenState.self, forKey: SlackFixture.seenKey))
    #expect(seen.timestamp == nil)
    await fixture.clock.advance(by: 3_600)
    #expect(fixture.fake?.mentionCalls == 1)
  }

  @MainActor
  @Test func replacingTheTokenRestartsPollingWithTheNewOne() async throws {
    let fixture = try SlackFixture()
    let model = try #require(fixture.model)
    model.tabDidAppear()
    try await waitUntil { fixture.fake?.mentionCalls == 1 }
    await settle()

    let replacement = "xoxp-9876543210-NEWNEWNEW-fedcba"
    #expect(model.saveToken(replacement))
    try await waitUntil { await fixture.storedToken == replacement }
    await settle()
    // The poll that follows keeps the usual spacing of ten seconds after the last one.
    #expect(fixture.fake?.mentionCalls == 1)
    await fixture.clock.advance(by: 10)
    try await waitUntil { fixture.fake?.read(\.tokens).contains(replacement) == true }
  }

  @MainActor
  @Test func aSlowTokenSaveCannotLeaveAnOldPollWritingState() async throws {
    let gated = SlackGatedService(result: [slackMention(1, at: 978_307_190)])
    let fixture = try SlackFixture(seen: 978_307_000, service: gated)
    let model = try #require(fixture.model)
    model.tabDidAppear()
    try await waitUntil { gated.startedCount == 1 }
    model.removeToken()
    try await waitUntil { !model.configuration.hasToken }
    gated.release()
    try await waitUntil { gated.finishedCount == 1 }
    await settle()
    #expect(model.mentions.isEmpty, "the late answer of the old token is dropped")
    #expect(model.unreadCount == 0)
  }
}

struct SlackModelActionTests {
  @MainActor
  @Test func aPresetSetsTheStatusWithItsExpiry() async throws {
    let fixture = try SlackFixture()
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    let meeting = try #require(model.configuration.presets.first { $0.name == "In a meeting" })

    model.apply(meeting)
    #expect(model.isBusy)
    try await finished(model)

    let status = try #require(fake.statuses.first)
    #expect(status.text == "In a meeting")
    #expect(status.emoji == ":spiral_calendar_pin:")
    #expect(status.expiresAt == fixture.clock.now.addingTimeInterval(60 * 60))
    #expect(fake.read(\.tokens) == [slackToken])
    #expect(model.notice == "Status: In a meeting.")
    // A status needs no polling and no account lookup.
    #expect(fake.authenticateCalls == 0)
    #expect(fake.mentionCalls == 0)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @MainActor
  @Test func aPresetWithoutDurationHasNoExpiry() async throws {
    let fixture = try SlackFixture()
    let model = try #require(fixture.model)
    model.apply(SlackStatusPreset(name: "Away", text: "Away", emoji: ":x:"))
    try await finished(model)
    #expect(fixture.fake?.statuses.first?.expiresAt == nil)
  }

  @MainActor
  @Test func clearingSendsAnEmptyStatus() async throws {
    let fixture = try SlackFixture()
    let model = try #require(fixture.model)
    model.clearStatus()
    try await finished(model)
    #expect(fixture.fake?.statuses == [.cleared])
    #expect(model.notice == "Status cleared.")
  }

  @MainActor
  @Test func presenceIsRememberedOnlyWhenSlackAccepted() async throws {
    let fixture = try SlackFixture()
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    model.setPresence(.away)
    try await finished(model)
    #expect(fake.presences == [.away])
    #expect(model.presence == .away)

    fake.set { $0.presenceError = .missingScope }
    model.setPresence(.auto)
    try await finished(model)
    #expect(model.presence == .away)
    #expect(model.notice == SlackError.missingScope.description)
    #expect(!model.isPolling, "a missing scope on a write does not touch polling")
  }

  @MainActor
  @Test func withoutATokenNothingIsSent() async throws {
    let fixture = try SlackFixture(hasToken: false)
    let model = try #require(fixture.model)
    model.clearStatus()
    model.setPresence(.away)
    model.apply(SlackStatusPreset(name: "x", text: "x", emoji: ""))
    await settle()
    #expect(fixture.fake?.requestCount == 0)
    #expect(model.notice == SlackError.missingToken.description)
    #expect(!model.isBusy)
  }

  @MainActor
  @Test func oneWriteAtATime() async throws {
    let fixture = try SlackFixture()
    let model = try #require(fixture.model)
    model.clearStatus()
    model.clearStatus()
    model.setPresence(.away)
    try await finished(model)
    #expect(fixture.fake?.statuses.count == 1)
    #expect(fixture.fake?.presences.isEmpty == true)
  }

  @MainActor
  @Test func aStatusSlackWouldNotAcceptIsNotSent() async throws {
    let fixture = try SlackFixture()
    let model = try #require(fixture.model)
    var preset = SlackStatusPreset(name: "Long", text: "x", emoji: ":ok:")
    preset.text = String(repeating: "x", count: 500)
    model.apply(preset)
    var odd = SlackStatusPreset(name: "Odd", text: "x", emoji: ":ok:")
    odd.emoji = "not an emoji"
    model.apply(odd)
    await settle()
    #expect(fixture.fake?.requestCount == 0)
    #expect(model.notice?.contains("Odd") == true)
  }

  @MainActor
  @Test func aRateLimitOnAWritePausesWritesAndPolling() async throws {
    let fixture = try SlackFixture()
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    fake.set { $0.statusError = .rateLimited(until: Date(timeIntervalSinceReferenceDate: 100)) }
    model.clearStatus()
    try await finished(model)
    #expect(model.notice == SlackError.rateLimited(until: nil).description)

    model.clearStatus()
    await settle()
    #expect(model.notice?.contains("Try again") == true)
    #expect(fake.statuses.isEmpty)
  }

  @MainActor
  @Test func aRejectedTokenOnAWriteHaltsPollingAndClearsTheData() async throws {
    let fixture = try SlackFixture(
      alerts: true, seen: 978_307_000,
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190)]))
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    try await waitUntil { fake.mentionCalls == 1 }
    await settle()
    fake.set { $0.statusError = .unauthorized }

    model.clearStatus()
    try await finished(model)
    #expect(model.mentions.isEmpty)
    #expect(fixture.activity == nil)
    #expect(!model.isPolling)
    #expect(model.status == .failed(SlackError.unauthorized.description))
  }

  @MainActor
  @Test func theCommandsOfThePluginWork() async throws {
    let fixture = try SlackFixture()
    let fake = try #require(fixture.fake)
    let id = fixture.pluginID

    // The preset commands follow the presets.
    let titles = fixture.hub.commands.search("slack status").map(\.command.title)
    #expect(titles.contains("Slack Status: Lunch"))
    #expect(titles.contains("Clear Slack Status"))

    let lunch = try #require(
      fixture.hub.commands.search("lunch").first { $0.id.plugin == id })
    #expect(fixture.hub.commands.perform(lunch.id))
    try await waitUntil { fake.statuses.count == 1 }
    #expect(fake.statuses.first?.text == "Lunch")

    // Refresh polls once even though no tab is open and alerts are off, then stays quiet.
    await settle()
    let refresh = ContributionID(plugin: id, key: SlackModel.refreshCommandKey)
    #expect(fixture.hub.commands.perform(refresh))
    try await waitUntil { fake.mentionCalls == 1 }
    await settle()
    #expect(fixture.model?.isPolling == false)
    #expect(fixture.clock.sleeperCount == 0)

    let model = try #require(fixture.model)
    model.configuration.presets = []
    await settle()
    #expect(fixture.hub.commands.search("lunch").isEmpty)
  }

  @MainActor
  @Test func presetsPersist() async throws {
    let fixture = try SlackFixture()
    let model = try #require(fixture.model)
    model.configuration.presets = [SlackStatusPreset(name: "Gym", text: "Gym", emoji: ":muscle:")]
    let stored = try #require(
      fixture.store.value(SlackConfiguration.self, forKey: SlackFixture.configurationKey))
    #expect(stored.presets.map(\.name) == ["Gym"])
  }
}
