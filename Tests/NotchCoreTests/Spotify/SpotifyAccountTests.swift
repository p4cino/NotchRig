import Foundation
import Testing

@testable import PluginMediaCore
@testable import PluginSpotify

/// Exchange, refresh and the queue request, against a fake network and a fake token store.
struct SpotifyAccountTests {
  private let clientID = SpotifyClientID(rawValue: spotifyTestClientID)!
  private let http = SpotifyFakeHTTP()
  private let origin = Date(timeIntervalSinceReferenceDate: 1000)

  private func tokens(
    access: String = "access-1", refresh: String = "refresh-1", expiresAt: Date? = nil,
    clientID: String = spotifyTestClientID
  ) -> SpotifyTokens {
    SpotifyTokens(
      clientID: clientID, accessToken: access, refreshToken: refresh,
      expiresAt: expiresAt ?? origin.addingTimeInterval(3600))
  }

  private func account(_ store: SpotifyFakeTokenStore) -> SpotifyAccount {
    SpotifyAccount(transport: SpotifyTransport(client: http), store: store)
  }

  private func body(_ request: URLRequest) -> [String: String] {
    let text = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    return Dictionary(
      uniqueKeysWithValues: text.split(separator: "&").map { pair in
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        return (parts[0], parts[1].removingPercentEncoding ?? "")
      })
  }

  // MARK: Exchange

  @Test func exchangeProvesPossessionOfTheVerifierAndStoresTheTokens() async throws {
    let store = SpotifyFakeTokenStore()
    let account = account(store)
    let authorization = SpotifyAuthorization(
      clientID: clientID, redirectURI: "http://127.0.0.1:50123/callback",
      verifier: "the-verifier", state: "s")
    await http.enqueue("/api/token", json: spotifyTokenJSON())
    try await account.connect(code: "the-code", authorization: authorization, now: origin)

    let sent = body(try #require(await http.requests.first))
    #expect(sent["grant_type"] == "authorization_code")
    #expect(sent["code"] == "the-code")
    #expect(sent["code_verifier"] == "the-verifier")
    #expect(sent["redirect_uri"] == "http://127.0.0.1:50123/callback")
    #expect(sent["client_id"] == spotifyTestClientID)
    #expect(sent["client_secret"] == nil)
    #expect(await store.tokens?.refreshToken == "refresh-1")
    #expect(try await account.accessToken(for: clientID, now: origin) == "access-1")
    #expect(await http.requests.count == 1)
  }

  @Test func refusedExchangeStoresNothing() async throws {
    let store = SpotifyFakeTokenStore()
    let account = account(store)
    let authorization = SpotifyAuthorization(
      clientID: clientID, redirectURI: "http://127.0.0.1:1/callback", verifier: "v", state: "s")
    await http.enqueue("/api/token", status: 400, json: "{\"error\":\"invalid_grant\"}")
    await #expect(throws: SpotifyError.authorizationFailed) {
      try await account.connect(code: "c", authorization: authorization, now: origin)
    }
    #expect(await store.tokens == nil)
    await #expect(throws: SpotifyError.notConnected) {
      try await account.accessToken(for: clientID, now: origin)
    }
  }

  // MARK: Refresh

  @Test func aValidTokenNeedsNoRequest() async throws {
    let account = account(SpotifyFakeTokenStore(tokens()))
    #expect(try await account.accessToken(for: clientID, now: origin) == "access-1")
    #expect(await http.requests.isEmpty)
  }

  @Test func anExpiredTokenIsRefreshedOnDemandAndRotationIsStored() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    let account = account(store)
    await http.enqueue(
      "/api/token", json: spotifyTokenJSON(access: "access-2", refresh: "refresh-2"))
    let later = origin.addingTimeInterval(3600)
    #expect(try await account.accessToken(for: clientID, now: later) == "access-2")

    let sent = body(try #require(await http.requests.first))
    #expect(sent["grant_type"] == "refresh_token")
    #expect(sent["refresh_token"] == "refresh-1")
    #expect(sent["client_id"] == spotifyTestClientID)
    #expect(sent["client_secret"] == nil)
    #expect(await store.tokens?.refreshToken == "refresh-2")
    #expect(await store.tokens?.accessToken == "access-2")
    // The new token is valid for another hour: no second refresh.
    #expect(
      try await account.accessToken(for: clientID, now: later.addingTimeInterval(60)) == "access-2")
    #expect(await http.requests.count == 1)
  }

  @Test func theRefreshTokenStaysWhenSpotifyDoesNotRotateIt() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    await http.enqueue("/api/token", json: spotifyTokenJSON(access: "access-2", refresh: nil))
    _ = try await account(store).accessToken(
      for: clientID, now: origin.addingTimeInterval(4000))
    #expect(await store.tokens?.refreshToken == "refresh-1")
  }

  @Test func simultaneousRequestsShareOneRefresh() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    let account = account(store)
    await http.hold("/api/token")
    await http.enqueue(
      "/api/token", json: spotifyTokenJSON(access: "access-2", refresh: "refresh-2"))
    let later = origin.addingTimeInterval(4000)
    async let first = account.accessToken(for: clientID, now: later)
    async let second = account.accessToken(for: clientID, now: later)
    try await Task.sleep(for: .milliseconds(50))
    await http.release()
    #expect(try await first == "access-2")
    #expect(try await second == "access-2")
    #expect(await http.requests(to: "/api/token").count == 1)
  }

  @Test func aRevokedRefreshTokenRemovesTheSession() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    let account = account(store)
    await http.enqueue("/api/token", status: 400, json: "{\"error\":\"invalid_grant\"}")
    await #expect(throws: SpotifyError.reauthorizationRequired) {
      try await account.accessToken(for: clientID, now: origin.addingTimeInterval(4000))
    }
    #expect(await store.tokens == nil)
  }

  @Test func aTemporaryFailureKeepsTheSession() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    let account = account(store)
    await http.enqueue("/api/token", status: 503, json: "{}")
    await #expect(throws: SpotifyError.server(status: 503)) {
      try await account.accessToken(for: clientID, now: origin.addingTimeInterval(4000))
    }
    await http.enqueue("/api/token", status: 429, json: "{}", headers: ["Retry-After": "30"])
    await #expect(throws: SpotifyError.rateLimited(retryAfter: 30)) {
      try await account.accessToken(for: clientID, now: origin.addingTimeInterval(4000))
    }
    #expect(await store.tokens != nil)
  }

  @Test func aMalformedRefreshAnswerChangesNothing() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    await http.enqueue("/api/token", json: "{\"access_token\":\"x\"}")
    await #expect(throws: SpotifyError.malformedResponse) {
      try await account(store).accessToken(for: clientID, now: origin.addingTimeInterval(4000))
    }
    #expect(await store.tokens == tokens())
  }

  @Test func aStoredSessionWithUnsafeTokensIsNotUsed() async throws {
    let account = account(SpotifyFakeTokenStore(tokens(access: "x\r\nHost: evil.test")))
    await #expect(throws: SpotifyError.notConnected) {
      try await account.accessToken(for: clientID, now: origin)
    }
    #expect(await http.requests.isEmpty)
  }

  @Test func tokensOfAnotherClientIDAreNotUsed() async throws {
    let other = String(repeating: "f", count: 32)
    let account = account(SpotifyFakeTokenStore(tokens(clientID: other)))
    await #expect(throws: SpotifyError.clientIDChanged) {
      try await account.accessToken(for: clientID, now: origin)
    }
    #expect(await http.requests.isEmpty)
  }

  @Test func aKeychainThatRefusesTheNewTokensStillServesThisSession() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    await store.failSaves(true)
    let account = account(store)
    await http.enqueue("/api/token", json: spotifyTokenJSON(access: "access-2"))
    let later = origin.addingTimeInterval(4000)
    await #expect(throws: SpotifyError.keychain) {
      try await account.accessToken(for: clientID, now: later)
    }
    #expect(try await account.accessToken(for: clientID, now: later) == "access-2")
    #expect(await http.requests.count == 1)
  }

  @Test func disconnectingDuringARefreshLeavesNothingBehind() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    let account = account(store)
    await http.hold("/api/token")
    await http.enqueue("/api/token", json: spotifyTokenJSON(access: "access-2"))
    let refreshing = Task {
      try await account.accessToken(for: clientID, now: origin.addingTimeInterval(4000))
    }
    try await Task.sleep(for: .milliseconds(50))
    try await account.disconnect()
    await http.release()
    _ = try? await refreshing.value
    #expect(await store.tokens == nil)
    await #expect(throws: SpotifyError.notConnected) {
      try await account.accessToken(for: clientID, now: origin)
    }
  }

  // MARK: Queue

  private func api(_ store: SpotifyFakeTokenStore) -> SpotifyWebAPI {
    let transport = SpotifyTransport(client: http)
    return SpotifyWebAPI(
      transport: transport, account: SpotifyAccount(transport: transport, store: store))
  }

  @Test func readsTheQueueWithTheBearerToken() async throws {
    await http.enqueue("/v1/me/player/queue", json: spotifyQueueJSON(["A", "B"]))
    let result = try await api(SpotifyFakeTokenStore(tokens())).upcoming(
      clientID: clientID, now: origin)
    #expect(result.map(\.title) == ["A", "B"])
    let request = try #require(await http.requests.first)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-1")
    #expect(request.url?.host == "api.spotify.com")
  }

  @Test func answersThatAreNotAQueueAreHandledOneByOne() async throws {
    let api = api(SpotifyFakeTokenStore(tokens()))
    await http.enqueue("/v1/me/player/queue", status: 204, json: "")
    #expect(try await api.upcoming(clientID: clientID, now: origin).isEmpty)
    await http.enqueue("/v1/me/player/queue", status: 403, json: "{}")
    await #expect(throws: SpotifyError.forbidden) {
      try await api.upcoming(clientID: clientID, now: origin)
    }
    await http.enqueue(
      "/v1/me/player/queue", status: 429, json: "{}", headers: ["Retry-After": "7"])
    await #expect(throws: SpotifyError.rateLimited(retryAfter: 7)) {
      try await api.upcoming(clientID: clientID, now: origin)
    }
    await http.enqueue(
      "/v1/me/player/queue", status: 302, json: "", headers: ["Location": "https://evil.test/"])
    await #expect(throws: SpotifyError.server(status: 302)) {
      try await api.upcoming(clientID: clientID, now: origin)
    }
  }

  @Test func aRefusedTokenIsRefreshedOnceThenTheSessionIsGivenUp() async throws {
    let store = SpotifyFakeTokenStore(tokens())
    let api = api(store)
    await http.enqueue("/v1/me/player/queue", status: 401, json: "{}")
    await http.enqueue("/v1/me/player/queue", json: spotifyQueueJSON(["A"]))
    await http.enqueue("/api/token", json: spotifyTokenJSON(access: "access-2"))
    #expect(try await api.upcoming(clientID: clientID, now: origin).count == 1)
    #expect(await http.requests(to: "/api/token").count == 1)
    #expect(
      await http.requests(to: "/v1/me/player/queue").last?.value(
        forHTTPHeaderField: "Authorization")
        == "Bearer access-2")

    let stubborn = SpotifyFakeHTTP()
    await stubborn.enqueue("/v1/me/player/queue", status: 401, json: "{}")
    await stubborn.enqueue("/api/token", json: spotifyTokenJSON(access: "access-3"))
    let transport = SpotifyTransport(client: stubborn)
    let other = SpotifyWebAPI(
      transport: transport,
      account: SpotifyAccount(transport: transport, store: SpotifyFakeTokenStore(tokens())))
    await #expect(throws: SpotifyError.reauthorizationRequired) {
      try await other.upcoming(clientID: clientID, now: origin)
    }
    #expect(await stubborn.requests(to: "/v1/me/player/queue").count == 2)
  }
}
