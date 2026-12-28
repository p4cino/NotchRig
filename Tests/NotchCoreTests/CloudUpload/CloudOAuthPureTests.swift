import Foundation
import Testing

@testable import PluginCloudUpload

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Suite("PluginCloudUpload OAuth: pure logic")
struct CloudOAuthPureTests {
  // MARK: PKCE

  @Test("SHA-256 matches the FIPS 180-4 vectors")
  func sha256Vectors() {
    func hex(_ text: String) -> String {
      CloudOAuthSHA256.hash(Array(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    #expect(hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(
      hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
        == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
  }

  @Test("PKCE challenge matches RFC 7636 appendix B and the generated verifier is long enough")
  func pkceVector() {
    let pair = CloudOAuthPKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
    #expect(pair.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

    let generated = CloudOAuthPKCE(random: CloudOAuthFakeRandom())
    #expect(generated.verifier.count == 43)
    let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
    #expect(generated.verifier.allSatisfy { unreserved.contains($0) })
    #expect(generated.challenge.count == 43)
    #expect(!"\(generated)".contains(generated.verifier))
  }

  @Test("Form encoding escapes everything but RFC 3986 unreserved characters")
  func formEncoding() {
    #expect(CloudOAuthEncoding.formEscape("a b&c=d/é~-._") == "a%20b%26c%3Dd%2F%C3%A9~-._")
    let body = CloudOAuthEncoding.formBody(["b": "2 3", "a": "1"])
    #expect(String(decoding: body, as: UTF8.self) == "a=1&b=2%203")
    #expect(CloudOAuthEncoding.constantTimeEquals("abc", "abc"))
    #expect(!CloudOAuthEncoding.constantTimeEquals("abc", "abd"))
    #expect(!CloudOAuthEncoding.constantTimeEquals("abc", "ab"))
  }

  // MARK: URLs

  @Test("Authorization URL carries PKCE, state, minimal scopes and offline access per provider")
  func authorizationURLs() throws {
    let google = try #require(
      CloudOAuthRequests.authorizationURL(
        provider: .googleDrive, clientID: "cid.apps.googleusercontent.com",
        redirectURI: "http://127.0.0.1:5555/callback", state: "STATE", codeChallenge: "CHAL"))
    let googleItems = try Self.query(google)
    #expect(google.host == "accounts.google.com")
    #expect(google.scheme == "https")
    #expect(googleItems["client_id"] == "cid.apps.googleusercontent.com")
    #expect(googleItems["redirect_uri"] == "http://127.0.0.1:5555/callback")
    #expect(googleItems["response_type"] == "code")
    #expect(googleItems["scope"] == "https://www.googleapis.com/auth/drive.file")
    #expect(googleItems["state"] == "STATE")
    #expect(googleItems["code_challenge"] == "CHAL")
    #expect(googleItems["code_challenge_method"] == "S256")
    #expect(googleItems["access_type"] == "offline")
    #expect(googleItems["client_secret"] == nil)

    let dropbox = try #require(
      CloudOAuthRequests.authorizationURL(
        provider: .dropbox, clientID: "appkey", redirectURI: "http://127.0.0.1:5555/callback",
        state: "STATE", codeChallenge: "CHAL"))
    let dropboxItems = try Self.query(dropbox)
    #expect(dropbox.host == "www.dropbox.com")
    #expect(dropboxItems["scope"] == "files.content.write sharing.write")
    #expect(dropboxItems["token_access_type"] == "offline")
    #expect(dropboxItems["code_challenge_method"] == "S256")
  }

  @Test("Every OAuth URL is HTTPS on a pinned host and the transport pins them all")
  func oauthHostsArePinned() {
    for provider in CloudProviderID.allCases {
      #expect(
        CloudUploadHTTPSecurity.isAllowedURL(
          provider.oauthAuthorizeURL, allowedHosts: provider.oauthAuthorizeHosts))
      #expect(
        CloudUploadHTTPSecurity.isAllowedURL(
          provider.oauthTokenURL, allowedHosts: provider.oauthEndpointHosts))
      #expect(
        CloudUploadHTTPSecurity.isAllowedURL(
          provider.oauthRevokeURL, allowedHosts: provider.oauthEndpointHosts))
      #expect(provider.oauthEndpointHosts.isSubset(of: CloudUploadConstants.allAllowedHTTPHosts))
      // The browser-only pages are never contacted by the app.
      #expect(
        provider.oauthAuthorizeHosts.isDisjoint(with: CloudUploadConstants.allAllowedHTTPHosts))
    }
    #expect(
      CloudUploadConstants.allAllowedHTTPHosts == [
        "www.googleapis.com", "oauth2.googleapis.com", "content.dropboxapi.com",
        "api.dropboxapi.com", "api.dropbox.com",
      ])
  }

  @Test("Client ID validation trims, bounds the length and rejects non-ASCII or inner spaces")
  func clientIDValidation() {
    #expect(CloudOAuthClientIDValidator.validate("  abc.123  ") == "abc.123")
    #expect(CloudOAuthClientIDValidator.validate("") == nil)
    #expect(CloudOAuthClientIDValidator.validate("   ") == nil)
    #expect(CloudOAuthClientIDValidator.validate("a b") == nil)
    #expect(CloudOAuthClientIDValidator.validate("a\nb") == nil)
    #expect(CloudOAuthClientIDValidator.validate("łódź") == nil)
    #expect(CloudOAuthClientIDValidator.validate(String(repeating: "a", count: 256)) != nil)
    #expect(CloudOAuthClientIDValidator.validate(String(repeating: "a", count: 257)) == nil)
  }

  @Test("Token request fields never include a client secret unless the user supplied one")
  func requestFields() {
    let exchange = CloudOAuthRequests.codeExchangeFields(
      clientID: "cid", clientSecret: nil, code: "C", verifier: "V", redirectURI: "http://r")
    #expect(exchange["client_secret"] == nil)
    #expect(exchange["grant_type"] == "authorization_code")
    #expect(exchange["code_verifier"] == "V")
    let withSecret = CloudOAuthRequests.refreshFields(
      clientID: "cid", clientSecret: "S", refreshToken: "R")
    #expect(withSecret["client_secret"] == "S")
    #expect(withSecret["grant_type"] == "refresh_token")
  }

  // MARK: Callback evaluation

  private static func request(
    target: String, method: String = "GET", host: String? = "127.0.0.1:5555",
    version: String = "HTTP/1.1"
  ) -> Data {
    var lines = ["\(method) \(target) \(version)"]
    if let host { lines.append("Host: \(host)") }
    lines.append("User-Agent: test")
    return Data(lines.joined(separator: "\r\n").utf8)
  }

  private static func evaluate(_ head: Data) -> CloudOAuthCallbackEvaluator.Outcome {
    CloudOAuthCallbackEvaluator.evaluate(head: head, expectedState: "GOOD-state_1", port: 5555)
  }

  @Test("A request with the matching state and a code is accepted")
  func callbackAccepted() {
    #expect(
      Self.evaluate(Self.request(target: "/callback?code=4%2F0AbC&state=GOOD-state_1"))
        == .accepted(.code("4/0AbC")))
    // Provider-side refusal still needs the right state.
    #expect(
      Self.evaluate(Self.request(target: "/callback?error=access_denied&state=GOOD-state_1"))
        == .accepted(.denied))
  }

  @Test("Wrong, missing, duplicate or foreign requests are rejected and never accepted")
  func callbackRejected() {
    let rejected: [(String, Data)] = [
      ("wrong state", Self.request(target: "/callback?code=X&state=BAD")),
      ("missing state", Self.request(target: "/callback?code=X")),
      ("empty state", Self.request(target: "/callback?code=X&state=")),
      (
        "duplicate state",
        Self.request(target: "/callback?code=X&state=GOOD-state_1&state=GOOD-state_1")
      ),
      ("duplicate code", Self.request(target: "/callback?code=X&code=Y&state=GOOD-state_1")),
      ("error without state", Self.request(target: "/callback?error=access_denied")),
      ("no code", Self.request(target: "/callback?state=GOOD-state_1")),
      ("empty code", Self.request(target: "/callback?code=&state=GOOD-state_1")),
      ("non-ASCII code", Self.request(target: "/callback?code=%C5%82&state=GOOD-state_1")),
      ("control in code", Self.request(target: "/callback?code=a%0Ab&state=GOOD-state_1")),
      ("wrong path", Self.request(target: "/other?code=X&state=GOOD-state_1")),
      ("path prefix", Self.request(target: "/callbackx?code=X&state=GOOD-state_1")),
      ("POST", Self.request(target: "/callback?code=X&state=GOOD-state_1", method: "POST")),
      (
        "foreign host",
        Self.request(target: "/callback?code=X&state=GOOD-state_1", host: "evil.example")
      ),
      (
        "wrong port",
        Self.request(target: "/callback?code=X&state=GOOD-state_1", host: "127.0.0.1:1")
      ),
      (
        "localhost host",
        Self.request(target: "/callback?code=X&state=GOOD-state_1", host: "localhost:5555")
      ),
      ("no host", Self.request(target: "/callback?code=X&state=GOOD-state_1", host: nil)),
      (
        "http/2 line",
        Self.request(target: "/callback?code=X&state=GOOD-state_1", version: "HTTP/2")
      ),
      ("garbage", Data("hello".utf8)),
      ("not utf8", Data([0xFF, 0xFE, 0xFD])),
      ("empty", Data()),
      (
        "oversized",
        Self.request(target: "/callback?code=X&state=GOOD-state_1")
          + Data(repeating: 0x41, count: CloudOAuthCallbackEvaluator.maximumRequestHeadBytes)
      ),
    ]
    for (name, head) in rejected {
      guard case .rejected = Self.evaluate(head) else {
        Issue.record("\(name) must be rejected")
        continue
      }
    }
    #expect(Self.evaluate(Self.request(target: "/other")) == .rejected(status: 404))
    #expect(
      Self.evaluate(Self.request(target: "/callback", method: "POST")) == .rejected(status: 405))
    // An empty expected state can never match.
    #expect(
      CloudOAuthCallbackEvaluator.evaluate(
        head: Self.request(target: "/callback?code=X&state="), expectedState: "", port: 5555)
        == .rejected(status: 400))
  }

  @Test("Answer pages are fixed, never reflect the request and forbid referrers and caching")
  func callbackResponse() {
    let ok = String(
      decoding: CloudOAuthCallbackEvaluator.responseData(for: .accepted(.code("SECRETCODE"))),
      as: UTF8.self)
    #expect(ok.hasPrefix("HTTP/1.1 200 OK\r\n"))
    #expect(!ok.contains("SECRETCODE"))
    #expect(ok.contains("Referrer-Policy: no-referrer"))
    #expect(ok.contains("Cache-Control: no-store"))
    #expect(ok.contains("Connection: close"))
    let bad = String(
      decoding: CloudOAuthCallbackEvaluator.responseData(for: .rejected(status: 405)),
      as: UTF8.self)
    #expect(bad.hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"))
  }

  // MARK: Tokens

  @Test("Token response parsing is strict")
  func tokenResponseParsing() throws {
    let now = Date(timeIntervalSince1970: 1000)
    let parsed = try CloudOAuthTokenResponse.parse(
      CloudOAuthTestJSON.token(scope: "https://www.googleapis.com/auth/drive.file extra"),
      provider: .googleDrive, now: now, previous: nil, requireRefreshToken: true)
    #expect(parsed.accessToken == "ya29.NEW_ACCESS")
    #expect(parsed.refreshToken == "1//REFRESH")
    #expect(parsed.expiresAt == now.addingTimeInterval(3599))

    func parse(_ data: Data, require: Bool = true, provider: CloudProviderID = .googleDrive) throws
    {
      _ = try CloudOAuthTokenResponse.parse(
        data, provider: provider, now: now, previous: nil, requireRefreshToken: require)
    }
    #expect(throws: CloudUploadError.unreadableResponse) { try parse(Data("[]".utf8)) }
    #expect(throws: CloudUploadError.unreadableResponse) { try parse(Data("nope".utf8)) }
    #expect(throws: CloudUploadError.unreadableResponse) {
      try parse(CloudOAuthTestJSON.token(tokenType: "mac"))
    }
    #expect(throws: CloudUploadError.unreadableResponse) {
      try parse(CloudOAuthTestJSON.token(access: "with space"))
    }
    #expect(throws: CloudUploadError.unreadableResponse) {
      try parse(CloudOAuthTestJSON.token(expiresIn: 0))
    }
    #expect(throws: CloudUploadError.unreadableResponse) {
      try parse(CloudOAuthTestJSON.token(expiresIn: 30 * 24 * 3600))
    }
    #expect(throws: CloudUploadError.unreadableResponse) {
      try parse(Data(#"{"access_token":"a","token_type":"Bearer","expires_in":"3600"}"#.utf8))
    }
    #expect(throws: CloudUploadError.unreadableResponse) {
      try parse(Data(#"{"access_token":"a","token_type":"Bearer","expires_in":true}"#.utf8))
    }
    #expect(throws: CloudUploadError.unreadableResponse) {
      try parse(CloudOAuthTestJSON.token(refresh: nil))
    }
    #expect(throws: CloudUploadError.unreadableResponse) {
      try parse(CloudOAuthTestJSON.token(refresh: "bad refresh"))
    }
    #expect(throws: CloudUploadError.oauthInsufficientScope(.googleDrive)) {
      try parse(CloudOAuthTestJSON.token(scope: "openid email"))
    }
    #expect(throws: CloudUploadError.oauthInsufficientScope(.dropbox)) {
      try parse(CloudOAuthTestJSON.token(scope: "files.content.write"), provider: .dropbox)
    }
    // A refresh answer may omit the refresh token: the previous one is kept.
    let previous = CloudOAuthTokenSet(accessToken: "old", refreshToken: "KEEP", expiresAt: now)
    let refreshed = try CloudOAuthTokenResponse.parse(
      CloudOAuthTestJSON.token(refresh: nil), provider: .dropbox, now: now, previous: previous,
      requireRefreshToken: false)
    #expect(refreshed.refreshToken == "KEEP")
  }

  @Test("Only known OAuth error codes survive; server descriptions are dropped")
  func errorCodeMapping() {
    #expect(
      CloudOAuthTokenResponse.errorCode(from: CloudOAuthTestJSON.error("invalid_grant"))
        == .invalidGrant)
    #expect(CloudOAuthTokenResponse.errorCode(from: CloudOAuthTestJSON.error("made_up")) == .other)
    #expect(CloudOAuthTokenResponse.errorCode(from: Data("<html>".utf8)) == .other)
    #expect(!CloudOAuthErrorCode.invalidGrant.description.contains("secret detail"))
  }

  @Test("Refresh policy: use, refresh shortly before expiry, or reconnect without a refresh token")
  func refreshPolicy() {
    let now = Date(timeIntervalSince1970: 10_000)
    func decision(expiresIn: TimeInterval, refresh: String? = "R")
      -> CloudOAuthRefreshPolicy.Decision
    {
      CloudOAuthRefreshPolicy.decision(
        for: CloudOAuthTokenSet(
          accessToken: "A", refreshToken: refresh, expiresAt: now.addingTimeInterval(expiresIn)),
        now: now)
    }
    #expect(decision(expiresIn: 3600) == .useAsIs)
    #expect(decision(expiresIn: 121) == .useAsIs)
    #expect(decision(expiresIn: 120) == .refresh)
    #expect(decision(expiresIn: 5) == .refresh)
    #expect(decision(expiresIn: -50) == .refresh)
    #expect(decision(expiresIn: 5, refresh: nil) == .reconnect)
    #expect(decision(expiresIn: 3600, refresh: nil) == .useAsIs)
  }

  @Test("A token set round-trips as one JSON document and refuses malformed items")
  func tokenSetCodable() throws {
    let set = CloudOAuthTokenSet(
      accessToken: "A.1", refreshToken: "R.1", expiresAt: Date(timeIntervalSince1970: 123_456))
    let data = try JSONEncoder().encode(set)
    #expect(try JSONDecoder().decode(CloudOAuthTokenSet.self, from: data) == set)
    #expect(!"\(set)".contains("A.1"))
    #expect(!"\(set.debugDescription)".contains("R.1"))

    for bad in [
      #"{"version":2,"access_token":"A","expires_at":1}"#,
      #"{"version":1,"access_token":"A B","expires_at":1}"#,
      #"{"version":1,"access_token":"A","refresh_token":"x y","expires_at":1}"#,
      #"{"version":1,"access_token":"A"}"#,
      #"{"access_token":"A","expires_at":1}"#,
    ] {
      #expect(throws: (any Error).self) {
        try JSONDecoder().decode(CloudOAuthTokenSet.self, from: Data(bad.utf8))
      }
    }
  }

  @Test("Old saved settings without OAuth fields still decode")
  func legacyConfigurationDecodes() throws {
    let legacy = Data(#"{"selectedProvider":"dropbox","configuredProviders":["dropbox"]}"#.utf8)
    let configuration = try JSONDecoder().decode(CloudUploadConfiguration.self, from: legacy)
    #expect(configuration.selectedProvider == .dropbox)
    #expect(configuration.hasCredential(for: .dropbox))
    #expect(configuration.oauthConnectedProviders.isEmpty)
    #expect(configuration.oauthClientIDs.isEmpty)
    let encoded = String(decoding: try JSONEncoder().encode(configuration), as: UTF8.self)
    #expect(!encoded.contains("token"))
  }

  private static func query(_ url: URL) throws -> [String: String] {
    let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
  }
}
