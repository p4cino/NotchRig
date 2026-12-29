import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import Testing

@testable import PluginSlack

/// Waits until the fake service has answered `count` searches, then lets the model finish.
@MainActor
private func answered(_ fixture: SlackFixture, searches count: Int) async throws {
  let fake = try #require(fixture.fake)
  try await waitUntil { fake.mentionCalls >= count && fixture.model?.status != .loading }
  await settle()
}

@MainActor
private func opened(_ fixture: SlackFixture) throws -> SlackModel {
  let model = try #require(fixture.model)
  model.tabDidAppear()
  return model
}

struct SlackModelLifecycleTests {
  @MainActor
  @Test func nothingHappensAtRest() async throws {
    let fixture = try SlackFixture()
    await settle()

    #expect(fixture.fake?.requestCount == 0)
    #expect(await fixture.keychainAccesses == 0)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.model?.isPolling == false)
    #expect(fixture.activity == nil)
    // Only the commands exist.
    #expect(!fixture.hub.commands.search("slack").isEmpty)
  }

  @MainActor
  @Test func withoutATokenTheTabDoesNothing() async throws {
    let fixture = try SlackFixture(hasToken: false)
    let model = try opened(fixture)
    await settle()

    #expect(fixture.fake?.requestCount == 0)
    #expect(await fixture.keychainAccesses == 0)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(!model.isPolling)
  }

  @MainActor
  @Test func openingTheTabPollsAtOnceThenEveryThirtySeconds() async throws {
    let fixture = try SlackFixture()
    let fake = try #require(fixture.fake)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)

    #expect(model.isPolling)
    #expect(fake.authenticateCalls == 1)
    #expect(fake.read(\.tokens).allSatisfy { $0 == slackToken })
    #expect(fixture.clock.sleeperCount == 1)

    await fixture.clock.advance(by: 29)
    #expect(fake.mentionCalls == 1)
    await fixture.clock.advance(by: 1)
    try await waitUntil { fake.mentionCalls == 2 }
    await settle()
    // The token and the account are remembered: one Keychain read, one auth.test.
    #expect(await fixture.keychainAccesses == 1)
    #expect(fake.authenticateCalls == 1)
  }

  @MainActor
  @Test func closingTheTabStopsPollingWhenAlertsAreOff() async throws {
    let fixture = try SlackFixture()
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    model.tabDidDisappear()
    await settle()

    #expect(!model.isPolling)
    #expect(fixture.clock.sleeperCount == 0)
    await fixture.clock.advance(by: 600)
    #expect(fixture.fake?.mentionCalls == 1)
  }

  @MainActor
  @Test func alertsAloneKeepPollingEveryTwoMinutes() async throws {
    let fixture = try SlackFixture(alerts: true)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    try await answered(fixture, searches: 1)
    #expect(model.isPolling)

    await fixture.clock.advance(by: 119)
    #expect(fake.mentionCalls == 1)
    await fixture.clock.advance(by: 1)
    try await waitUntil { fake.mentionCalls == 2 }
  }

  @MainActor
  @Test func closingTheTabAfterAPollDoesNotRepollAtOnce() async throws {
    let fixture = try SlackFixture(alerts: true)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    try await answered(fixture, searches: 1)
    model.tabDidAppear()
    await fixture.clock.advance(by: 10)
    try await waitUntil { fake.mentionCalls == 2 }
    await settle()
    model.tabDidDisappear()
    await settle()

    await fixture.clock.advance(by: 119)
    #expect(fake.mentionCalls == 2)
    await fixture.clock.advance(by: 1)
    try await waitUntil { fake.mentionCalls == 3 }
  }

  @MainActor
  @Test func switchingAlertsOnStartsPollingAndOffStopsIt() async throws {
    let fixture = try SlackFixture()
    let model = try #require(fixture.model)
    await settle()
    #expect(!model.isPolling)

    model.configuration.mentionAlertsEnabled = true
    try await answered(fixture, searches: 1)
    #expect(model.isPolling)

    model.configuration.mentionAlertsEnabled = false
    await settle()
    #expect(!model.isPolling)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @MainActor
  @Test func disablingThePluginStopsEverythingAndLateAnswersChangeNothing() async throws {
    let gated = SlackGatedService(result: [slackMention(1, at: 978_307_190)])
    let fixture = try SlackFixture(alerts: true, seen: 978_307_000, service: gated)
    try await waitUntil { gated.startedCount == 1 }
    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    gated.release()
    try await waitUntil { gated.finishedCount == 1 }
    await settle()

    #expect(fixture.model == nil)
    #expect(fixture.activity == nil)
    #expect(fixture.clock.sleeperCount == 0)
    await fixture.clock.advance(by: 1_000)
    #expect(gated.startedCount == 1)
    #expect(fixture.hub.commands.search("slack").isEmpty)
  }

  @MainActor
  @Test func disablingWhileTheAlertIsShownWithdrawsIt() async throws {
    let fixture = try SlackFixture(
      alerts: true, seen: 978_307_000,
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190)]))
    try await answered(fixture, searches: 1)
    #expect(fixture.activity != nil)

    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await settle()
    #expect(fixture.activity == nil)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @MainActor
  @Test func enablingAgainDoesNotPollUntilAskedTo() async throws {
    let fixture = try SlackFixture()
    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    fixture.hub.plugins.setEnabled(true, for: fixture.pluginID)
    await settle()
    #expect(fixture.model != nil)
    #expect(fixture.fake?.requestCount == 0)
    #expect(fixture.clock.sleeperCount == 0)
  }
}

struct SlackModelFailureTests {
  @MainActor
  @Test func aRejectedTokenStopsPollingAndOnlyTheUserRestartsIt() async throws {
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [.failure(.unauthorized)]))
    let fake = try #require(fixture.fake)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)

    #expect(model.status == .failed(SlackError.unauthorized.description))
    #expect(!model.isPolling)
    #expect(fixture.clock.sleeperCount == 0)
    await fixture.clock.advance(by: 3_600)
    #expect(fake.mentionCalls == 1)

    // Reopening the tab is not enough: the token is still bad.
    model.tabDidDisappear()
    model.tabDidAppear()
    await settle()
    #expect(fake.mentionCalls == 1)

    // Pressing Refresh after fixing it elsewhere polls again, and reads the Keychain again.
    fake.set { $0.mentionResults = [.success([])] }
    model.refresh()
    try await waitUntil { fake.mentionCalls == 2 }
    await settle()
    #expect(await fixture.keychainAccesses == 2)
    #expect(model.isPolling)
    if case .loaded = model.status {} else { Issue.record("expected loaded, got \(model.status)") }
  }

  @MainActor
  @Test func everyProblemOnlyTheUserCanFixHaltsPolling() async throws {
    for error in [SlackError.missingScope, .forbidden, .keychain] {
      let fixture = try SlackFixture(service: SlackFakeService(mentions: [.failure(error)]))
      let model = try opened(fixture)
      try await answered(fixture, searches: 1)
      #expect(!model.isPolling, "\(error)")
      #expect(fixture.clock.sleeperCount == 0, "\(error)")
      #expect(model.status == .failed(error.description))
    }
  }

  @MainActor
  @Test func aRateLimitIsHonouredToTheSecond() async throws {
    let reset = Date(timeIntervalSinceReferenceDate: 90)
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [
        .failure(.rateLimited(until: reset)), .success([]),
      ]))
    let fake = try #require(fixture.fake)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    #expect(model.isPolling, "a rate limit is waited out, not given up on")

    await fixture.clock.advance(by: 30)
    await fixture.clock.advance(by: 30)
    #expect(fake.mentionCalls == 1, "not at the normal interval")
    // Pressing Refresh during the pause is refused.
    model.refresh()
    await settle()
    #expect(fake.mentionCalls == 1)
    #expect(model.notice?.contains("limiting") == true)

    await fixture.clock.advance(by: 31)
    try await waitUntil { fake.mentionCalls == 2 }
  }

  @MainActor
  @Test func transientFailuresBackOff() async throws {
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [.failure(.network)]))
    let fake = try #require(fixture.fake)
    _ = try opened(fixture)
    try await answered(fixture, searches: 1)

    // 30 s after the first failure, 60 after the second, 120 after the third.
    await fixture.clock.advance(by: 30)
    try await waitUntil { fake.mentionCalls == 2 }
    await settle()
    await fixture.clock.advance(by: 59)
    #expect(fake.mentionCalls == 2)
    await fixture.clock.advance(by: 1)
    try await waitUntil { fake.mentionCalls == 3 }
    await settle()
    await fixture.clock.advance(by: 119)
    #expect(fake.mentionCalls == 3)
    await fixture.clock.advance(by: 1)
    try await waitUntil { fake.mentionCalls == 4 }
  }

  @MainActor
  @Test func aFlagWithoutATokenInTheKeychainHalts() async throws {
    let fixture = try SlackFixture(keychain: InMemoryKeychain())
    let model = try opened(fixture)
    try await waitUntil { model.status != .loading && model.status != .idle }
    #expect(model.status == .failed(SlackError.missingToken.description))
    #expect(!model.isPolling)
    #expect(fixture.fake?.requestCount == 0)
  }

  @MainActor
  @Test func aRefusedKeychainHaltsAndTheTextHasNoStatusCode() async throws {
    let fixture = try SlackFixture(keychain: SlackRefusingKeychain())
    let model = try opened(fixture)
    try await waitUntil { model.status != .loading && model.status != .idle }
    #expect(model.status == .failed(SlackError.keychain.description))
    #expect(!model.isPolling)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.fake?.requestCount == 0)
  }

  @MainActor
  @Test func noMessageTextOrTokenIsEverWrittenToTheStore() async throws {
    let fixture = try SlackFixture(
      alerts: true, seen: 978_307_000,
      service: SlackFakeService(mentions: [
        slackMention(1, at: 978_307_190, text: "TOPSECRET quarterly numbers")
      ]))
    let model = try #require(fixture.model)
    try await answered(fixture, searches: 1)
    model.markRead()
    model.configuration.presets.append(
      SlackStatusPreset(name: "x", text: "status text", emoji: ":x:"))
    await settle()

    let stored = fixture.storedText
    #expect(!stored.contains("TOPSECRET"))
    #expect(!stored.contains(slackToken))
    #expect(!stored.contains("xoxp"))
    #expect(!stored.contains("quarterly"))
    // What is stored: settings and a timestamp.
    #expect(stored.contains("mentionAlertsEnabled"))
    #expect(stored.contains("timestamp"))
  }
}

struct SlackModelMentionTests {
  @MainActor
  @Test func theFirstPollDrawsTheLineAndNothingOldIsUnread() async throws {
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [
        slackMention(1, at: 978_307_100), slackMention(2, at: 978_307_190),
      ]))
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)

    #expect(model.mentions.count == 2)
    #expect(model.unreadCount == 0)
    #expect(fixture.activity == nil)
    let seen = try #require(fixture.store.value(SlackSeenState.self, forKey: SlackFixture.seenKey))
    #expect(seen.timestamp == fixture.epoch)
  }

  @MainActor
  @Test func newMentionsWhileTheTabIsOpenAreUnreadButNoAlert() async throws {
    let fixture = try SlackFixture(
      alerts: true, seen: 978_307_000,
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190)]))
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)

    #expect(model.unreadCount == 1)
    #expect(model.isUnread(model.mentions[0]))
    #expect(fixture.activity == nil, "the user is looking at the list")

    model.tabDidDisappear()
    #expect(model.unreadCount == 0, "leaving the tab counts as reading")
    #expect(!model.isUnread(model.mentions[0]))
  }

  @MainActor
  @Test func aNewMentionRaisesTheAlertOnceAndItEndsByItself() async throws {
    let fixture = try SlackFixture(
      alerts: true, seen: 978_307_000,
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190, text: "TOPSECRET")]))
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    try await answered(fixture, searches: 1)

    let activity = try #require(fixture.activity)
    #expect(activity.content == .text("1 mention"))
    #expect(!"\(activity)".contains("TOPSECRET"), "the alert says how many, never what")
    #expect(model.unreadCount == 1)

    await fixture.clock.advance(by: SlackActivityPlanner.lifetime)
    #expect(fixture.activity == nil, "it ends by itself")

    // The same mention is not announced again by the next poll.
    await fixture.clock.advance(by: 120)
    try await waitUntil { fake.mentionCalls == 2 }
    await settle()
    #expect(fixture.activity == nil)
    #expect(model.unreadCount == 1)

    // A newer one is.
    fake.set {
      $0.mentionResults = [
        .success([slackMention(2, at: 978_307_400), slackMention(1, at: 978_307_190)])
      ]
    }
    await fixture.clock.advance(by: 120)
    try await waitUntil { fake.mentionCalls == 3 }
    await settle()
    #expect(fixture.activity?.content == .text("2 mentions"))
  }

  @MainActor
  @Test func noAlertWhenAlertsAreOff() async throws {
    let fixture = try SlackFixture(
      seen: 978_307_000,
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190)]))
    _ = try opened(fixture)
    try await answered(fixture, searches: 1)
    fixture.model?.tabDidDisappear()
    await settle()
    #expect(fixture.activity == nil)
  }

  @MainActor
  @Test func openingTheTabOrMarkingReadEndsTheAlert() async throws {
    for useTab in [true, false] {
      let fixture = try SlackFixture(
        alerts: true, seen: 978_307_000,
        service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190)]))
      let model = try #require(fixture.model)
      try await answered(fixture, searches: 1)
      #expect(fixture.activity != nil)

      if useTab { model.tabDidAppear() } else { model.markRead() }
      await settle()
      #expect(fixture.activity == nil)
      #expect(model.unreadCount == (useTab ? 1 : 0))
    }
  }

  @MainActor
  @Test func theReadLineIsRemembered() async throws {
    let fixture = try SlackFixture(
      alerts: true, seen: 978_307_000,
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190)]))
    let model = try #require(fixture.model)
    try await answered(fixture, searches: 1)
    model.markRead()
    let seen = try #require(fixture.store.value(SlackSeenState.self, forKey: SlackFixture.seenKey))
    #expect(seen.timestamp == 978_307_190)
  }

  @MainActor
  @Test func authorNamesAreLookedUpAFewAtATimeAndFallBackToTheHandle() async throws {
    let mentions = (1...7).map {
      slackMention($0, at: 978_307_100 + Double($0), author: "U\($0)", handle: "handle\($0)")
    }
    let service = SlackFakeService(mentions: mentions)
    service.set { $0.names = ["U1": "Ada L", "U2": "Bo", "U3": "Cy", "U4": "Di", "U5": "Ed"] }
    let fixture = try SlackFixture(service: service)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)

    #expect(service.read(\.nameCalls).count == SlackModel.maximumNameLookupsPerPoll)
    let byID = Dictionary(uniqueKeysWithValues: model.mentions.map { ($0.authorID, $0) })
    #expect(model.authorName(of: try #require(byID["U1"])) == "Ada L")
    #expect(model.authorName(of: try #require(byID["U7"])) == "handle7", "not resolved yet")

    // Lookups that fail are not retried every poll forever, and fall back to the handle.
    await fixture.clock.advance(by: 30)
    try await waitUntil { service.mentionCalls == 2 }
    await settle()
    #expect(model.authorName(of: try #require(byID["U7"])) == "handle7")
  }

  @MainActor
  @Test func aRateLimitedLookupStopsTheLookups() async throws {
    let service = SlackFakeService(
      mentions: (1...3).map {
        slackMention($0, at: 978_307_100, author: "U\($0)")
      })
    service.set { $0.nameError = .rateLimited(until: nil) }
    let fixture = try SlackFixture(service: service)
    _ = try opened(fixture)
    try await answered(fixture, searches: 1)
    #expect(service.read(\.nameCalls).count == 1)
  }

  @MainActor
  @Test func anAuthorWithoutAnythingIsSomeone() async throws {
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_100, author: "", handle: "")]
      ))
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    #expect(model.authorName(of: model.mentions[0]) == "Someone")
    #expect(fixture.fake?.read(\.nameCalls).isEmpty == true)
  }
}

struct SlackModelReviewRegressionTests {
  @MainActor
  @Test func aRateLimitFromANameLookupPausesTheNextPoll() async throws {
    let service = SlackFakeService(mentions: [slackMention(1, at: 978_307_100, author: "U2")])
    service.set { $0.nameError = .rateLimited(until: Date(timeIntervalSinceReferenceDate: 300)) }
    let fixture = try SlackFixture(service: service)
    _ = try opened(fixture)
    try await answered(fixture, searches: 1)
    #expect(service.read(\.nameCalls).count == 1)

    await fixture.clock.advance(by: 30)
    await fixture.clock.advance(by: 30)
    #expect(service.mentionCalls == 1, "the pause Slack asked for holds")
    await fixture.clock.advance(by: 241)
    try await waitUntil { service.mentionCalls == 2 }
  }

  @MainActor
  @Test func lookupsThatFailAreNotRepeatedEveryPoll() async throws {
    let mentions = (1...3).map { slackMention($0, at: 978_307_100, author: "U\($0)") }
    let service = SlackFakeService(mentions: mentions)  // no names known: every lookup fails
    let fixture = try SlackFixture(service: service)
    _ = try opened(fixture)
    try await answered(fixture, searches: 1)
    #expect(service.read(\.nameCalls).count == 3)

    await fixture.clock.advance(by: 30)
    try await waitUntil { service.mentionCalls == 2 }
    await settle()
    #expect(service.read(\.nameCalls).count == 3)
  }

  @MainActor
  @Test func aMissingUsersReadScopeStopsAllLookups() async throws {
    let mentions = (1...4).map { slackMention($0, at: 978_307_100, author: "U\($0)") }
    let service = SlackFakeService(mentions: mentions)
    service.set { $0.nameError = .missingScope }
    let fixture = try SlackFixture(service: service)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    #expect(service.read(\.nameCalls).count == 1)
    #expect(model.isPolling, "the list still works without names")
    #expect(model.mentions.count == 4)
    await fixture.clock.advance(by: 30)
    try await waitUntil { service.mentionCalls == 2 }
    await settle()
    #expect(service.read(\.nameCalls).count == 1)
  }

  @MainActor
  @Test func aRejectedTokenInANameLookupHaltsPolling() async throws {
    let service = SlackFakeService(mentions: [slackMention(1, at: 978_307_100, author: "U2")])
    service.set { $0.nameError = .unauthorized }
    let fixture = try SlackFixture(service: service)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    try await waitUntil { !model.isPolling }
    #expect(model.status == .failed(SlackError.unauthorized.description))
    #expect(model.mentions.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @MainActor
  @Test func openingTheTabWhileARefreshIsInFlightStillStartsTheLoop() async throws {
    let gated = SlackGatedService(result: [])
    let fixture = try SlackFixture(service: gated)
    let model = try #require(fixture.model)
    model.refresh()
    try await waitUntil { gated.startedCount == 1 }
    model.tabDidAppear()
    gated.release()
    gated.release()
    await settle()
    try await waitUntil { model.isPolling && fixture.clock.sleeperCount == 1 }
    #expect(model.isPolling)
    // The loop that replaced the single poll runs every thirty seconds, with the usual spacing.
    await fixture.clock.advance(by: 10)
    try await waitUntil { gated.startedCount >= 2 }
  }

  @MainActor
  @Test func aRefreshWithNothingElseWantingPollsExactlyOnce() async throws {
    let fixture = try SlackFixture()
    let model = try #require(fixture.model)
    model.refresh()
    try await answered(fixture, searches: 1)
    #expect(!model.isPolling)
    #expect(fixture.clock.sleeperCount == 0)
    await fixture.clock.advance(by: 3_600)
    #expect(fixture.fake?.mentionCalls == 1)
  }

  @MainActor
  @Test func aClockSetBackDoesNotStallPolling() async throws {
    let fixture = try SlackFixture()
    let fake = try #require(fixture.fake)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    model.tabDidDisappear()
    await settle()

    fixture.clock.setBack(by: 86_400)
    model.tabDidAppear()
    await settle()
    await fixture.clock.advance(by: 10)
    try await waitUntil { fake.mentionCalls == 2 }
  }

  @MainActor
  @Test func aClockSetBackVoidsARateLimitPause() async throws {
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [
        .failure(.rateLimited(until: Date(timeIntervalSinceReferenceDate: 90))), .success([]),
      ]))
    let fake = try #require(fixture.fake)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    model.refresh()
    #expect(model.notice?.contains("limiting") == true)

    fixture.clock.setBack(by: 86_400)
    model.refresh()
    // A manual refresh still respects the planner's minimum spacing, so let it elapse.
    await fixture.clock.advance(by: SlackPollPlanner.minimumSpacing)
    try await waitUntil { fake.mentionCalls == 2 }
  }

  @MainActor
  @Test func aReplacedTokenDrawsANewReadLineInsteadOfAlerting() async throws {
    let fixture = try SlackFixture(
      alerts: true, seen: 978_307_000,
      service: SlackFakeService(mentions: [slackMention(1, at: 978_307_190)]))
    let model = try #require(fixture.model)
    try await answered(fixture, searches: 1)
    await fixture.clock.advance(by: SlackActivityPlanner.lifetime)
    #expect(fixture.activity == nil)

    // Another workspace's token: what is older than now was not missed.
    fixture.fake?.set { $0.mentionResults = [.success([slackMention(7, at: 978_307_150)])] }
    #expect(model.saveToken("xoxp-9876543210-OTHERWORKSPACE-fedcba"))
    try await waitUntil { await fixture.storedToken == "xoxp-9876543210-OTHERWORKSPACE-fedcba" }
    await settle()
    // The background poll keeps its two-minute spacing from the last one.
    await fixture.clock.advance(by: 100)
    try await waitUntil { fixture.fake?.mentionCalls == 2 }
    await settle()
    #expect(model.unreadCount == 0)
    #expect(fixture.activity == nil)
  }

  @MainActor
  @Test func replacingTheTokenKeepsAPauseSlackAskedFor() async throws {
    let fixture = try SlackFixture(
      service: SlackFakeService(mentions: [
        .failure(.rateLimited(until: Date(timeIntervalSinceReferenceDate: 600)))
      ]))
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    #expect(model.saveToken("xoxp-9876543210-NEWNEWNEW-fedcba"))
    try await waitUntil { await fixture.storedToken == "xoxp-9876543210-NEWNEWNEW-fedcba" }
    await settle()
    model.refresh()
    #expect(model.notice?.contains("limiting") == true)
  }

  @MainActor
  @Test func failuresKeepBackingOffAcrossTabToggles() async throws {
    let fixture = try SlackFixture(service: SlackFakeService(mentions: [.failure(.network)]))
    let fake = try #require(fixture.fake)
    let model = try opened(fixture)
    try await answered(fixture, searches: 1)
    await fixture.clock.advance(by: 30)
    try await waitUntil { fake.mentionCalls == 2 }
    await settle()

    model.tabDidDisappear()
    model.tabDidAppear()
    await settle()
    await fixture.clock.advance(by: 10)
    try await waitUntil { fake.mentionCalls == 3 }
    await settle()
    // Third failure in a row: the next wait is 120 s, not 30.
    await fixture.clock.advance(by: 100)
    #expect(fake.mentionCalls == 3)
  }
}

/// A Keychain whose writes wait for `release()`, so a test can act while a token is being saved.
actor SlackSlowKeychain: KeychainStore {
  private var secrets: [KeychainItem: String]
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false

  init(_ secrets: [KeychainItem: String]) { self.secrets = secrets }

  func secret(for item: KeychainItem) async -> String? { secrets[item] }

  func setSecret(_ secret: String, for item: KeychainItem) async {
    if !isOpen { await withCheckedContinuation { waiters.append($0) } }
    secrets[item] = secret
  }

  func removeSecret(for item: KeychainItem) async { secrets[item] = nil }

  func release() {
    isOpen = true
    for waiter in waiters { waiter.resume() }
    waiters = []
  }
}

struct SlackModelTokenRaceTests {
  @MainActor
  @Test func nothingPollsOrWritesWhileATokenIsBeingSaved() async throws {
    let keychain = SlackSlowKeychain([SlackModel.keychainItem: slackToken])
    let fixture = try SlackFixture(keychain: keychain)
    let fake = try #require(fixture.fake)
    let model = try #require(fixture.model)
    let replacement = "xoxp-9876543210-NEWNEWNEW-fedcba"

    #expect(model.saveToken(replacement))
    await settle()
    // The write is stuck. Opening the tab, Refresh and a status all wait.
    model.tabDidAppear()
    model.refresh()
    model.clearStatus()
    await settle()
    #expect(fake.requestCount == 0)
    #expect(!model.isPolling)
    #expect(model.notice?.contains("being updated") == true)

    await keychain.release()
    try await waitUntil { fake.mentionCalls == 1 }
    // The poll that follows used the new token, never the old one.
    #expect(fake.read(\.tokens).allSatisfy { $0 == replacement })
  }
}

struct SlackModelTokenGateTests {
  @MainActor
  @Test func twoUpdatesInOneTurnNeverLeaveTheGateClosed() async throws {
    let fixture = try SlackFixture(hasToken: false)
    let model = try #require(fixture.model)
    // The first update is cancelled before it can run.
    #expect(model.saveToken("xoxp-1111111111-FIRSTFIRST-aaaaaa"))
    model.removeToken()
    try await waitUntil { await fixture.storedToken == nil && !model.configuration.hasToken }
    await settle()

    #expect(model.saveToken(slackToken))
    try await waitUntil { model.configuration.hasToken }
    await settle()
    model.tabDidAppear()
    try await waitUntil { fixture.fake?.mentionCalls == 1 }
    #expect(model.isPolling)
    model.clearStatus()
    try await waitUntil { fixture.fake?.statuses.count == 1 }
  }

  @MainActor
  @Test func threeUpdatesInARowEndWithTheLastOne() async throws {
    let fixture = try SlackFixture(hasToken: false)
    let model = try #require(fixture.model)
    #expect(model.saveToken("xoxp-1111111111-FIRSTFIRST-aaaaaa"))
    #expect(model.saveToken("xoxp-2222222222-SECONDSECOND-bbbbbb"))
    #expect(model.saveToken(slackToken))
    try await waitUntil { await fixture.storedToken == slackToken }
    await settle()
    model.tabDidAppear()
    try await waitUntil { fixture.fake?.mentionCalls == 1 }
    #expect(fixture.fake?.read(\.tokens).allSatisfy { $0 == slackToken } == true)
  }
}

struct SlackModelReviewTwoTests {
  @MainActor
  @Test func resolvedNamesAreObservedAfterTheList() async throws {
    let service = SlackFakeService(mentions: [slackMention(1, at: 978_307_100, author: "U2")])
    service.set { $0.names = ["U2": "Ada L"] }
    let fixture = try SlackFixture(service: service)
    let model = try opened(fixture)
    let changed = Box<Bool>()
    withObservationTracking {
      _ = model.authorName(of: slackMention(1, at: 978_307_100, author: "U2"))
    } onChange: {
      changed.set(true)
    }
    try await answered(fixture, searches: 1)
    #expect(changed.value == true)
  }

  @MainActor
  @Test func aTransientLookupFailureIsRetriedAFewTimesOnePerPoll() async throws {
    let mentions = [
      slackMention(1, at: 978_307_100, author: "U1"),
      slackMention(2, at: 978_307_100, author: "U2"),
    ]
    let service = SlackFakeService(mentions: mentions)
    service.set { $0.nameError = .network }
    let fixture = try SlackFixture(service: service)
    _ = try opened(fixture)
    try await answered(fixture, searches: 1)
    #expect(service.read(\.nameCalls) == ["U1"], "one failure ends the lookups of that poll")

    for poll in 2...4 {
      await fixture.clock.advance(by: poll == 2 ? 30 : 30 * pow(2, Double(poll - 2)))
      try await waitUntil { service.mentionCalls >= poll }
      await settle()
    }
    // Three failures for U1, then it is left alone and U2 gets its turn.
    #expect(service.read(\.nameCalls).prefix(3).allSatisfy { $0 == "U1" })
    #expect(service.read(\.nameCalls).count <= 4)
  }

  @MainActor
  @Test func aMissingUserIsRememberedAtOnce() async throws {
    let service = SlackFakeService(mentions: [slackMention(1, at: 978_307_100, author: "U1")])
    service.set { $0.nameError = .api(code: "user_not_found") }
    let fixture = try SlackFixture(service: service)
    _ = try opened(fixture)
    try await answered(fixture, searches: 1)
    await fixture.clock.advance(by: 30)
    try await waitUntil { service.mentionCalls == 2 }
    await settle()
    #expect(service.read(\.nameCalls) == ["U1"])
  }
}
