import Foundation
import NotchCore
import NotchPluginSDK
import OAuthLoopback
import PluginKeychain
import Testing

@testable import PluginCloudUpload

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@MainActor
private struct CloudOAuthFlowHarness {
  let listener = CloudOAuthFakeListener()
  let browser = CloudOAuthFakeBrowser()
  let http: CloudUploadStubHTTPClient
  let flow: CloudOAuthFlow
  static let now = Date(timeIntervalSince1970: 1_000_000)

  init(
    answers: [CloudUploadStubHTTPClient.Answer] = [],
    sleep: @escaping CloudOAuthFlow.Sleeper = CloudOAuthTestSleep.never
  ) {
    http = CloudUploadStubHTTPClient(answers: answers)
    flow = CloudOAuthFlow(
      client: CloudOAuthClient(http: http), listener: listener, browser: browser,
      random: CloudOAuthFakeRandom(), sleep: sleep)
  }

  /// Makes the "browser" finish the sign-in as soon as the page opens: the redirect carries the
  /// state of that page, plus `code` or `error`.
  func completeSignIn(code: String? = "AUTH-CODE", error: String? = nil) {
    let listener = self.listener
    let browser = self.browser
    browser.onOpen = { _ in
      listener.sessions.last?.deliver(browser.redirect(code: code, error: error))
    }
  }

  func connect(
    _ provider: CloudProviderID = .googleDrive, clientID: String = "my-client",
    secret: String? = nil
  ) async throws -> CloudOAuthTokenSet {
    try await flow.connect(
      provider: provider, clientID: clientID, clientSecret: secret, now: { Self.now })
  }
}

@Suite("PluginCloudUpload OAuth: client and flow")
@MainActor
struct CloudOAuthFlowTests {
  // MARK: Client

  @Test("Code exchange posts PKCE fields to the pinned token endpoint and parses the answer")
  func exchangeRequest() async throws {
    let http = CloudUploadStubHTTPClient(answers: [.init(body: CloudOAuthTestJSON.token())])
    let tokens = try await CloudOAuthClient(http: http).exchangeCode(
      provider: .googleDrive, clientID: "cid", clientSecret: "SEC", code: "THE-CODE",
      verifier: "THE-VERIFIER", redirectURI: "http://127.0.0.1:5/callback",
      now: Date(timeIntervalSince1970: 50))
    #expect(tokens.accessToken == "ya29.NEW_ACCESS")
    #expect(tokens.expiresAt == Date(timeIntervalSince1970: 50 + 3599))

    let request = try #require(http.requests.first)
    #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/token")
    #expect(request.httpMethod == "POST")
    #expect(
      request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    let fields = CloudOAuthTestJSON.formFields(try #require(http.bodies.first))
    #expect(fields["grant_type"] == "authorization_code")
    #expect(fields["code"] == "THE-CODE")
    #expect(fields["code_verifier"] == "THE-VERIFIER")
    #expect(fields["client_id"] == "cid")
    #expect(fields["client_secret"] == "SEC")
    #expect(fields["redirect_uri"] == "http://127.0.0.1:5/callback")
    // Nothing secret travels in the URL.
    #expect(request.url?.query == nil)
  }

  @Test("Dropbox exchange without a client secret never sends one")
  func dropboxExchangeHasNoSecret() async throws {
    let http = CloudUploadStubHTTPClient(answers: [.init(body: CloudOAuthTestJSON.token())])
    _ = try await CloudOAuthClient(http: http).exchangeCode(
      provider: .dropbox, clientID: "key", clientSecret: nil, code: "C", verifier: "V",
      redirectURI: "http://127.0.0.1:5/callback", now: Date())
    #expect(http.requests.first?.url?.host == "api.dropboxapi.com")
    #expect(CloudOAuthTestJSON.formFields(try #require(http.bodies.first))["client_secret"] == nil)
  }

  @Test("Token endpoint failures map to known codes without leaking server text or secrets")
  func exchangeFailures() async {
    func attempt(_ answer: CloudUploadStubHTTPClient.Answer) async -> CloudUploadError? {
      do {
        _ = try await CloudOAuthClient(http: CloudUploadStubHTTPClient(answers: [answer]))
          .exchangeCode(
            provider: .googleDrive, clientID: "cid", clientSecret: nil, code: "SECRET-CODE",
            verifier: "SECRET-VERIFIER", redirectURI: "http://127.0.0.1:5/callback", now: Date())
        return nil
      } catch let error as CloudUploadError {
        return error
      } catch {
        return .network
      }
    }
    let rejected = await attempt(
      .init(status: 400, body: CloudOAuthTestJSON.error("invalid_grant")))
    #expect(rejected == .oauthRejected(.invalidGrant))
    #expect(
      await attempt(.init(status: 401, body: CloudOAuthTestJSON.error("invalid_client")))
        == .oauthRejected(.invalidClient))
    #expect(
      await attempt(.init(status: 400, body: Data("<html>SECRET-CODE</html>".utf8)))
        == .oauthRejected(.other))
    #expect(await attempt(.init(status: 302, body: Data())) == .blockedRequest)
    #expect(await attempt(.init(status: 429, body: Data())) == .rateLimited)
    #expect(
      await attempt(.init(status: 503, body: Data("SECRET-CODE".utf8)))
        == .server(status: 503, message: ""))
    #expect(await attempt(.init(status: 200, body: Data("{}".utf8))) == .unreadableResponse)
    #expect(
      await attempt(
        .init(
          status: 200, url: URL(string: "https://evil.example/token"),
          body: CloudOAuthTestJSON.token())) == .blockedRequest)
    for error in [rejected].compactMap({ $0 }) {
      #expect(!error.description.contains("SECRET"))
    }
  }

  @Test("Refresh keeps the old refresh token and turns invalid_grant into reconnect")
  func refreshBehaviour() async throws {
    let old = CloudOAuthTokenSet(
      accessToken: "old", refreshToken: "KEEP-ME", expiresAt: Date(timeIntervalSince1970: 0))
    let http = CloudUploadStubHTTPClient(answers: [
      .init(body: CloudOAuthTestJSON.token(access: "fresh", refresh: nil))
    ])
    let refreshed = try await CloudOAuthClient(http: http).refresh(
      provider: .dropbox, clientID: "key", clientSecret: nil, tokens: old,
      now: Date(timeIntervalSince1970: 10))
    #expect(refreshed.accessToken == "fresh")
    #expect(refreshed.refreshToken == "KEEP-ME")
    let fields = CloudOAuthTestJSON.formFields(try #require(http.bodies.first))
    #expect(fields["grant_type"] == "refresh_token")
    #expect(fields["refresh_token"] == "KEEP-ME")

    let dead = CloudUploadStubHTTPClient(answers: [
      .init(status: 400, body: CloudOAuthTestJSON.error("invalid_grant"))
    ])
    await #expect(throws: CloudUploadError.oauthReconnectRequired(.googleDrive)) {
      _ = try await CloudOAuthClient(http: dead).refresh(
        provider: .googleDrive, clientID: "cid", clientSecret: nil, tokens: old, now: Date())
    }
    await #expect(throws: CloudUploadError.oauthReconnectRequired(.googleDrive)) {
      _ = try await CloudOAuthClient(http: dead).refresh(
        provider: .googleDrive, clientID: "cid", clientSecret: nil,
        tokens: CloudOAuthTokenSet(accessToken: "a", refreshToken: nil, expiresAt: Date()),
        now: Date())
    }
  }

  @Test(
    "Revoke is best effort: Google sends the refresh token, Dropbox a Bearer header, errors are swallowed"
  )
  func revokeRequests() async throws {
    let tokens = CloudOAuthTokenSet(
      accessToken: "ACCESS", refreshToken: "REFRESH", expiresAt: Date())
    let google = CloudUploadStubHTTPClient(answers: [.init(status: 500, body: Data())])
    await CloudOAuthClient(http: google).revoke(provider: .googleDrive, tokens: tokens)
    #expect(google.requests.first?.url?.absoluteString == "https://oauth2.googleapis.com/revoke")
    #expect(CloudOAuthTestJSON.formFields(try #require(google.bodies.first))["token"] == "REFRESH")

    let dropbox = CloudUploadStubHTTPClient()
    await CloudOAuthClient(http: dropbox).revoke(provider: .dropbox, tokens: tokens)
    let request = try #require(dropbox.requests.first)
    #expect(request.url?.absoluteString == "https://api.dropboxapi.com/2/auth/token/revoke")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ACCESS")
  }

  // MARK: Flow

  @Test("Connect: listener first, browser opens the PKCE URL, one matching redirect is exchanged")
  func flowSuccess() async throws {
    let harness = CloudOAuthFlowHarness(answers: [.init(body: CloudOAuthTestJSON.token())])
    harness.completeSignIn()
    let tokens = try await harness.connect(.googleDrive, clientID: "  my-client  ", secret: "S")

    #expect(tokens.accessToken == "ya29.NEW_ACCESS")
    #expect(harness.listener.openCount == 1)
    let session = try #require(harness.listener.sessions.first)
    #expect(session.closeCount >= 1)
    #expect(!harness.flow.isRunning)

    let query = harness.browser.lastQuery
    #expect(harness.browser.opened.count == 1)
    #expect(harness.browser.opened.first?.host == "accounts.google.com")
    #expect(query["client_id"] == "my-client")
    #expect(!harness.browser.lastState.isEmpty)
    #expect(query["redirect_uri"] == "http://127.0.0.1:54321/callback")

    // The verifier sent in the exchange belongs to the challenge shown to the browser.
    let fields = CloudOAuthTestJSON.formFields(try #require(harness.http.bodies.first))
    #expect(fields["code"] == "AUTH-CODE")
    #expect(fields["redirect_uri"] == "http://127.0.0.1:54321/callback")
    #expect(fields["client_secret"] == "S")
    let verifier = try #require(fields["code_verifier"])
    #expect(CloudOAuthPKCE(verifier: verifier).challenge == query["code_challenge"])
    #expect(verifier != harness.browser.lastState)
  }

  @Test("A refused sign-in, a missing browser and a dead listener stop cleanly and send nothing")
  func flowFailures() async throws {
    let denied = CloudOAuthFlowHarness()
    denied.completeSignIn(code: nil, error: "access_denied")
    await #expect(throws: CloudUploadError.oauthDenied) { _ = try await denied.connect() }
    #expect(denied.http.requests.isEmpty)
    #expect(try #require(denied.listener.sessions.first).closeCount >= 1)

    let noBrowser = CloudOAuthFlowHarness()
    noBrowser.browser.result = false
    await #expect(throws: CloudUploadError.oauthBrowserFailed) { _ = try await noBrowser.connect() }
    #expect(try #require(noBrowser.listener.sessions.first).closeCount >= 1)
    #expect(noBrowser.http.requests.isEmpty)

    let noListener = CloudOAuthFlowHarness()
    noListener.listener.failure = CloudUploadError.network
    await #expect(throws: CloudUploadError.oauthListenerFailed) {
      _ = try await noListener.connect()
    }
    #expect(noListener.browser.opened.isEmpty)

    let badClient = CloudOAuthFlowHarness()
    await #expect(throws: CloudUploadError.oauthInvalidClientID) {
      _ = try await badClient.connect(clientID: "has space")
    }
    #expect(badClient.listener.openCount == 0)
    #expect(badClient.browser.opened.isEmpty)
  }

  @Test("The two-minute timer closes the listener and reports a timeout")
  func flowTimeout() async throws {
    let harness = CloudOAuthFlowHarness(sleep: CloudOAuthTestSleep.immediate)
    await #expect(throws: CloudUploadError.oauthTimedOut) { _ = try await harness.connect() }
    #expect(try #require(harness.listener.sessions.first).closeCount >= 1)
    #expect(harness.http.requests.isEmpty)
    #expect(!harness.flow.isRunning)
  }

  @Test("cancelActive closes the listener synchronously and ends the sign-in as cancelled")
  func flowCancel() async throws {
    let harness = CloudOAuthFlowHarness()
    let task = Task { try await harness.connect() }
    while harness.browser.opened.isEmpty { await Task.yield() }
    let session = try #require(harness.listener.sessions.first)
    #expect(harness.flow.isRunning)
    harness.flow.cancelActive()
    #expect(session.closeCount == 1)
    await #expect(throws: CloudUploadError.cancelled) { _ = try await task.value }
    #expect(harness.http.requests.isEmpty)
    #expect(!harness.flow.isRunning)
  }

  @Test("A second connect while one is running is refused")
  func flowBusy() async throws {
    let harness = CloudOAuthFlowHarness()
    let first = Task { try await harness.connect() }
    while harness.browser.opened.isEmpty { await Task.yield() }
    await #expect(throws: CloudUploadError.oauthBusy) { _ = try await harness.connect() }
    #expect(harness.listener.openCount == 1)
    harness.flow.cancelActive()
    _ = try? await first.value
  }

  @Test("A token endpoint rejection ends the connect with a code-only error")
  func flowExchangeRejected() async throws {
    let harness = CloudOAuthFlowHarness(answers: [
      .init(status: 400, body: CloudOAuthTestJSON.error("invalid_client"))
    ])
    harness.completeSignIn(code: "C")
    await #expect(throws: CloudUploadError.oauthRejected(.invalidClient)) {
      _ = try await harness.connect()
    }
    #expect(try #require(harness.listener.sessions.first).closeCount >= 1)
  }
}
