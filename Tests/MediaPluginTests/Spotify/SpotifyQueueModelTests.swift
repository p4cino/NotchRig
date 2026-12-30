import Foundation
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import PluginMediaCore
import Testing

@testable import PluginSpotify

/// The sign-in flow, the Keychain, the polling and the teardown of the whole plugin.
@MainActor
struct SpotifyQueueModelTests {
  private let fixture = SpotifyFixture()
  private let queuePath = "/v1/me/player/queue"

  private func start(clientID: String? = spotifyTestClientID) async throws {
    try fixture.register(clientID: clientID)
    await settle()
  }

  private var model: SpotifyQueueModel {
    get throws { try #require(fixture.queue) }
  }

  private func queueRequests() async -> Int {
    await fixture.http.requests(to: queuePath).count
  }

  // MARK: Nothing at rest

  @Test func startingDoesNothingAndAsksForNothing() async throws {
    try await start()
    await fixture.http.enqueue(queuePath, json: spotifyQueueJSON(["A"]))
    #expect(try model.connection == .disconnected)
    #expect(await fixture.http.requests.isEmpty)
    #expect(await fixture.keychain.readCount == 0)
    #expect(await fixture.keychain.writeCount == 0)
    #expect(fixture.listener.sessions.isEmpty)
    #expect(fixture.opened.urls.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
    // Showing the list of a signed-out plugin does not start anything either.
    await fixture.showQueue()
    #expect(await fixture.http.requests.isEmpty)
    #expect(fixture.listener.sessions.isEmpty)
  }

  @Test func aSignedInPluginTouchesNeitherKeychainNorNetworkUntilTheListIsShown() async throws {
    try await start()
    try await fixture.signIn()
    fixture.restart()
    await settle()
    #expect(try model.connection == .connected)
    let reads = await fixture.keychain.readCount
    let requests = await fixture.http.requests.count
    await fixture.http.enqueue(queuePath, json: spotifyQueueJSON(["A"]))
    await settle()
    #expect(await fixture.keychain.readCount == reads)
    #expect(await fixture.http.requests.count == requests)

    await fixture.showQueue()
    #expect(await fixture.keychain.readCount == reads + 1)
    #expect(fixture.upNext == ["A"])
  }

  // MARK: Sign in

  @Test func signInOpensTheBrowserOnceAndAcceptsTheAnswerOfItsOwnAttempt() async throws {
    try await start()
    try await fixture.signIn()

    let url = try #require(fixture.opened.urls.first)
    #expect(fixture.opened.urls.count == 1)
    #expect(url.scheme == "https")
    #expect(url.host == "accounts.spotify.com")
    let items = Dictionary(
      uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        ?? [])
        .map { ($0.name, $0.value ?? "") })
    #expect(items["client_id"] == spotifyTestClientID)
    #expect(items["response_type"] == "code")
    #expect(items["redirect_uri"] == "http://127.0.0.1:50123/callback")
    #expect(items["code_challenge_method"] == "S256")
    #expect(items["scope"] == "user-read-playback-state user-read-currently-playing")
    #expect(items["client_secret"] == nil)
    #expect(items["code_verifier"] == nil)

    #expect(try model.connection == .connected)
    #expect(try model.notice == nil)
    #expect(fixture.listener.sessions.count == 1)
    #expect((fixture.listener.session?.closeCount ?? 0) >= 0)
    let stored = try #require(await fixture.keychain.storedTokens)
    #expect(stored.accessToken == "access-1")
    #expect(stored.refreshToken == "refresh-1")
    #expect(stored.clientID == spotifyTestClientID)
    let exchange = await fixture.http.requests(to: "/api/token")
    #expect(exchange.count == 1)
    let sent = String(decoding: exchange[0].httpBody ?? Data(), as: UTF8.self)
    #expect(sent.contains("code_verifier="))
    #expect(sent.contains("code=the-code"))
    // No queue request: nobody looks at the list.
    #expect(await queueRequests() == 0)
  }

  @Test func theSecretsNeverReachTheBrowserURL() async throws {
    try await start()
    try await fixture.signIn()
    let sent = String(
      decoding: try #require(await fixture.http.requests(to: "/api/token").first?.httpBody),
      as: UTF8.self)
    let verifier = sent.split(separator: "&").first { $0.hasPrefix("code_verifier=") }
      .map { String($0.dropFirst("code_verifier=".count)) }
    let url = try #require(fixture.opened.urls.first).absoluteString
    #expect(try #require(verifier).count >= 43)
    #expect(!url.contains(try #require(verifier)))
  }

  @Test func aRequestWithTheWrongStateDoesNotEndTheSignIn() async throws {
    try await start()
    await fixture.http.enqueue("/api/token", json: spotifyTokenJSON())
    try model.connect()
    await settle()
    let session = try #require(fixture.listener.session)
    #expect(!session.deliver("code=forged&state=wrong"))
    #expect(!session.deliver("code=forged"))
    await settle()
    #expect(try model.connection == .connecting)
    #expect(await fixture.http.requests(to: "/api/token").isEmpty)

    let state = try #require(fixture.opened.state)
    #expect(session.deliver("code=real&state=\(state)"))
    await settle()
    #expect(try model.connection == .connected)
    #expect(!session.deliver("code=again&state=\(state)"))
    #expect(await fixture.http.requests(to: "/api/token").count == 1)
  }

  @Test func decliningInTheBrowserEndsTheAttemptWithoutTokens() async throws {
    try await start()
    try model.connect()
    await settle()
    let state = try #require(fixture.opened.state)
    fixture.listener.session?.deliver("error=access_denied&state=\(state)")
    await settle()
    #expect(try model.connection == .disconnected)
    #expect(try model.notice == .accessDenied)
    #expect(await fixture.http.requests.isEmpty)
    #expect(await fixture.keychain.storedTokens == nil)
    #expect(try model.canConnect)
  }

  @Test func aCallbackWithoutACodeFails() async throws {
    try await start()
    try model.connect()
    await settle()
    let state = try #require(fixture.opened.state)
    fixture.listener.session?.deliver("state=\(state)")
    await settle()
    #expect(try model.notice == .authorizationFailed)
    #expect(try model.connection == .disconnected)
  }

  @Test func silenceEndsTheAttemptAndClosesTheListener() async throws {
    try await start()
    try model.connect()
    await settle()
    let session = try #require(fixture.listener.session)
    await fixture.clock.advance(by: SpotifyQueueModel.signInTimeout - 1)
    #expect(try model.connection == .connecting)
    #expect(session.isWaiting)
    await fixture.clock.advance(by: 2)
    #expect(try model.connection == .disconnected)
    #expect(try model.notice == .timedOut)
    #expect(session.closeCount >= 1)
    #expect(!session.isWaiting)
    #expect(await fixture.http.requests.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func cancellingClosesTheListenerAndAllowsANewAttempt() async throws {
    try await start()
    try model.connect()
    await settle()
    let first = try #require(fixture.listener.session)
    try model.cancelConnect()
    await settle()
    #expect(try model.connection == .disconnected)
    #expect(first.closeCount >= 1)
    #expect(fixture.clock.sleeperCount == 0)

    try await fixture.signIn()
    #expect(fixture.listener.sessions.count == 2)
    #expect(try model.connection == .connected)
  }

  @Test func cancellingDuringTheExchangeLeavesNoTokensBehind() async throws {
    try await start()
    await fixture.http.hold("/api/token")
    await fixture.http.enqueue("/api/token", json: spotifyTokenJSON())
    try model.connect()
    await settle()
    let state = try #require(fixture.opened.state)
    fixture.listener.session?.deliver("code=c&state=\(state)")
    try await Task.sleep(for: .milliseconds(30))
    try model.cancelConnect()
    await fixture.http.release()
    try await Task.sleep(for: .milliseconds(100))
    await settle()
    #expect(try model.connection == .disconnected)
    #expect(await fixture.keychain.storedTokens == nil)
  }

  @Test func theBrowserThatCannotBeOpenedClosesTheListener() async throws {
    try await start()
    fixture.opened.canOpen = false
    try model.connect()
    await settle()
    #expect(try model.notice == .browserUnavailable)
    #expect(try model.connection == .disconnected)
    #expect((fixture.listener.session?.closeCount ?? 0) >= 1)
  }

  @Test func aListenerThatCannotOpenOpensNoBrowser() async throws {
    try await start()
    fixture.listener.failure = .listenerUnavailable
    try model.connect()
    await settle()
    #expect(try model.notice == .listenerUnavailable)
    #expect(fixture.opened.urls.isEmpty)
  }

  @Test func withoutSecureRandomNumbersNothingIsOpened() async throws {
    let fixture = SpotifyFixture(random: SpotifyFakeRandom(failing: true))
    try fixture.register()
    await settle()
    try #require(fixture.queue).connect()
    await settle()
    #expect(fixture.queue?.notice == .randomUnavailable)
    #expect(fixture.opened.urls.isEmpty)
    #expect((fixture.listener.session?.closeCount ?? 0) >= 1)
  }

  @Test func signInNeedsAValidClientID() async throws {
    try await start(clientID: nil)
    #expect(try !model.canConnect)
    try model.connect()
    await settle()
    #expect(try model.notice == .notConfigured)
    #expect(fixture.listener.sessions.isEmpty)
    #expect(fixture.opened.urls.isEmpty)
  }

  @Test func aSecondPressWhileWaitingStartsNothing() async throws {
    try await start()
    try model.connect()
    try model.connect()
    await settle()
    #expect(fixture.listener.sessions.count == 1)
    #expect(fixture.opened.urls.count == 1)
  }

  @Test func exchangeFailureLeavesNothingStored() async throws {
    try await start()
    await fixture.http.enqueue("/api/token", status: 400, json: "{}")
    try model.connect()
    await settle()
    let state = try #require(fixture.opened.state)
    fixture.listener.session?.deliver("code=c&state=\(state)")
    await settle()
    #expect(try model.notice == .authorizationFailed)
    #expect(try model.connection == .disconnected)
    #expect(await fixture.keychain.storedTokens == nil)
    #expect(
      fixture.store.data(forKey: "plugin.\(fixture.pluginID).\(SpotifyQueueModel.connectedKey)")
        == nil)
  }

  // MARK: Sign out

  @Test func disconnectingRemovesTheTokensAndEmptiesTheList() async throws {
    try await start()
    try await fixture.signIn()
    await fixture.http.enqueue(queuePath, json: spotifyQueueJSON(["A", "B"]))
    await fixture.showQueue()
    #expect(fixture.upNext == ["A", "B"])

    try model.disconnect()
    await settle()
    #expect(try model.connection == .disconnected)
    #expect(fixture.upNext.isEmpty)
    #expect(await fixture.keychain.storedTokens == nil)
    #expect(await fixture.keychain.removeCount >= 1)

    fixture.restart()
    await settle()
    #expect(try model.connection == .disconnected)
    await fixture.showQueue()
    #expect(await queueRequests() == 1)
  }

  // MARK: Polling

  private func signedInAndLooking(titles: [String] = ["A"]) async throws {
    try await start()
    try await fixture.signIn()
    await fixture.http.enqueue(queuePath, json: spotifyQueueJSON(titles))
    await fixture.showQueue()
  }

  @Test func theListIsReadOnceWhenItAppearsAndNotWhileNothingPlays() async throws {
    try await signedInAndLooking(titles: ["A", "B"])
    #expect(await queueRequests() == 1)
    #expect(fixture.upNext == ["A", "B"])
    await fixture.clock.advance(by: 600)
    #expect(await queueRequests() == 1)
  }

  @Test func whilePlayingItIsReadAgainEveryIntervalAndOnTrackChanges() async throws {
    try await signedInAndLooking()
    #expect(await queueRequests() == 1)
    fixture.play("One")
    await settle()
    // The list was read an instant ago, so the read for the new state waits for the spacing.
    #expect(await queueRequests() == 1)
    await fixture.clock.advance(by: SpotifyQueueModel.minimumReadSpacing)
    #expect(await queueRequests() == 2)

    await fixture.http.enqueue(queuePath, json: spotifyQueueJSON(["B"]))
    await fixture.clock.advance(by: SpotifyQueueModel.pollInterval)
    #expect(await queueRequests() == 3)
    #expect(fixture.upNext == ["B"])

    fixture.play("Two")
    await settle()
    #expect(await queueRequests() == 3)
    await fixture.clock.advance(by: SpotifyQueueModel.minimumReadSpacing)
    #expect(await queueRequests() == 4)
  }

  @Test func aBurstOfPlayerChangesCannotMakeABurstOfRequests() async throws {
    try await signedInAndLooking()
    for index in 0..<20 {
      fixture.play("Track \(index)")
      await settle()
    }
    #expect(await queueRequests() <= 3)
    await fixture.clock.advance(by: SpotifyQueueModel.minimumReadSpacing)
    #expect(await queueRequests() <= 4)
  }

  @Test func pausingEndsTheTimerAfterOneLastRead() async throws {
    try await signedInAndLooking()
    fixture.play("One")
    await fixture.clock.advance(by: SpotifyQueueModel.minimumReadSpacing)
    let playing = await queueRequests()
    fixture.play("One", state: "Paused")
    await fixture.clock.advance(by: SpotifyQueueModel.minimumReadSpacing)
    #expect(await queueRequests() == playing + 1)
    await fixture.clock.advance(by: 600)
    #expect(await queueRequests() == playing + 1)
  }

  @Test func hidingTheListStopsReading() async throws {
    try await signedInAndLooking()
    fixture.play("One")
    await settle()
    let count = await queueRequests()
    await fixture.showQueue(false)
    await fixture.clock.advance(by: 600)
    #expect(await queueRequests() == count)
    fixture.play("Two")
    await settle()
    #expect(await queueRequests() == count)

    await fixture.showQueue()
    #expect(await queueRequests() == count + 1)
  }

  @Test func failuresBackOffAndRecover() async throws {
    try await start()
    try await fixture.signIn()
    fixture.play("One")
    await fixture.http.enqueue(queuePath, status: 503, json: "{}")
    await fixture.showQueue()
    #expect(try model.notice == .server(status: 503))
    let count = await queueRequests()
    await fixture.clock.advance(by: SpotifyQueueModel.pollInterval)
    #expect(await queueRequests() == count)
    await fixture.http.enqueue(queuePath, json: spotifyQueueJSON(["A"]))
    await fixture.clock.advance(by: SpotifyQueueModel.pollInterval * 2)
    #expect(await queueRequests() == count + 1)
    #expect(try model.notice == nil)
    #expect(fixture.upNext == ["A"])
  }

  @Test func rateLimitsAreHonoured() {
    #expect(
      SpotifyQueueModel.backoff(after: .rateLimited(retryAfter: 90), failures: 1) == 90)
    #expect(
      SpotifyQueueModel.backoff(after: .rateLimited(retryAfter: 1), failures: 1)
        == SpotifyQueueModel.pollInterval)
    #expect(
      SpotifyQueueModel.backoff(after: .rateLimited(retryAfter: 86_400), failures: 1)
        == SpotifyQueueModel.maximumBackoff)
    #expect(
      SpotifyQueueModel.backoff(after: .network, failures: 50) == SpotifyQueueModel.maximumBackoff)
  }

  @Test func aFailureRetryingCannotFixIsNotRetried() async throws {
    try await start()
    try await fixture.signIn()
    fixture.play("One")
    await fixture.http.enqueue(queuePath, status: 403, json: "{}")
    await fixture.showQueue()
    #expect(try model.notice == .forbidden)
    let count = await queueRequests()
    await fixture.clock.advance(by: 3000)
    #expect(await queueRequests() == count)
    #expect(try model.connection == .connected)
  }

  @Test func anEndedSessionSignsTheUserOutAndClearsTheKeychain() async throws {
    try await start()
    try await fixture.signIn(tokens: spotifyTokenJSON(expiresIn: 30))
    await fixture.http.enqueue("/api/token", status: 400, json: "{\"error\":\"invalid_grant\"}")
    await fixture.showQueue()
    await settle()
    #expect(try model.connection == .disconnected)
    #expect(try model.notice == .reauthorizationRequired)
    #expect(await fixture.keychain.storedTokens == nil)
    #expect(fixture.upNext.isEmpty)
  }

  @Test func changingTheClientIDEndsTheSession() async throws {
    try await start()
    try await fixture.signIn()
    try #require(fixture.plugin?.settings).clientIDText = String(repeating: "a", count: 32)
    await fixture.showQueue()
    await settle()
    #expect(try model.connection == .disconnected)
    #expect(try model.notice == .clientIDChanged)
    #expect(await queueRequests() == 0)
  }

  @Test func aKeychainThatCannotBeReadShowsAnErrorAndStaysQuiet() async throws {
    try await start()
    try await fixture.signIn()
    fixture.restart()
    await settle()
    await fixture.keychain.failReads(true)
    await fixture.showQueue()
    #expect(try model.notice == .keychain)
    #expect(await queueRequests() == 0)
  }

  // MARK: Teardown

  @Test func disablingThePluginCancelsEverything() async throws {
    try await signedInAndLooking()
    fixture.play("One")
    await settle()
    let count = await queueRequests()
    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await fixture.clock.advance(by: 3600)
    #expect(await queueRequests() == count)
    #expect(fixture.media.session(SpotifyFixture.source) == nil)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func disablingDuringSignInClosesTheListenerAndStoresNothing() async throws {
    try await start()
    await fixture.http.enqueue("/api/token", json: spotifyTokenJSON())
    try model.connect()
    await settle()
    let session = try #require(fixture.listener.session)
    let state = try #require(fixture.opened.state)
    fixture.hub.plugins.setEnabled(false, for: fixture.pluginID)
    await settle()
    #expect(session.closeCount >= 1)
    #expect(!session.deliver("code=late&state=\(state)"))
    await settle()
    #expect(await fixture.http.requests.isEmpty)
    #expect(await fixture.keychain.storedTokens == nil)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test func theVisibleListIsRememberedAcrossARestartOfThePlugin() async throws {
    try await signedInAndLooking(titles: ["A"])
    await fixture.http.enqueue(queuePath, json: spotifyQueueJSON(["Z"]))
    fixture.restart()
    await settle()
    #expect(fixture.upNext == ["Z"])
  }

  @Test func tokensAreOnlyEverInTheKeychainSlot() async throws {
    try await start()
    try await fixture.signIn(
      tokens: spotifyTokenJSON(access: "TOPSECRET-ACCESS", refresh: "TOPSECRET-REFRESH"))
    for (key, data) in fixture.store.storage {
      let text = String(decoding: data, as: UTF8.self)
      #expect(!text.contains("TOPSECRET"), "\(key)")
    }
    let secrets = await fixture.keychain.secrets
    #expect(secrets.keys.map(\.service) == ["dev.notchrig.spotify"])
  }

  @Test func theManifestDeclaresWhatThePluginMayAskFor() {
    #expect(SpotifyPlugin.manifest.permissions == [.automation, .keychain])
  }
}
