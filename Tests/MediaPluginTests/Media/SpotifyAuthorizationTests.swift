import Foundation
import NotchPluginSDK
import Testing

@testable import PluginMediaCore
@testable import PluginSpotify

struct SpotifyAuthorizationTests {
  private static let validID = "0123456789abcdef0123456789abcdef"
  private let authorization: SpotifyAuthorization

  /// Verifier and digest from RFC 7636, appendix B.
  private static let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
  private static let digest = Data([
    19, 211, 30, 150, 26, 26, 216, 236, 47, 22, 177, 12, 76, 152, 46, 8,
    118, 168, 120, 173, 109, 241, 68, 86, 110, 225, 137, 74, 203, 112, 249, 195,
  ])
  private static let challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

  init() throws {
    authorization = SpotifyAuthorization(
      clientID: try #require(SpotifyClientID(rawValue: Self.validID)),
      redirectURI: "http://127.0.0.1:8080/callback",
      verifier: Self.verifier,
      state: "expected"
    )
  }

  private func callback(_ query: String) throws -> URL {
    try #require(URL(string: "http://127.0.0.1:8080/callback?\(query)"))
  }

  @Test func authorizationURLCarriesChallengeButNotVerifier() throws {
    let url = try #require(authorization.authorizationURL { _ in Self.digest })
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    #expect(url.host() == "accounts.spotify.com")
    #expect(values["client_id"] == Self.validID)
    #expect(values["code_challenge"] == Self.challenge)
    #expect(values["code_challenge_method"] == "S256")
    #expect(values["redirect_uri"] == "http://127.0.0.1:8080/callback")
    #expect(values["state"] == "expected")
    #expect(!url.absoluteString.contains(Self.verifier))
  }

  #if canImport(CryptoKit)
    @Test func systemDigestMatchesSpecification() throws {
      let url = try #require(authorization.authorizationURL())
      #expect(url.absoluteString.contains("code_challenge=\(Self.challenge)"))
    }
  #endif

  @Test func acceptsOnlyCallbackOfThisAttempt() throws {
    #expect(try authorization.code(from: callback("code=abc&state=expected")) == "abc")
    #expect(throws: SpotifyAuthorization.CallbackError.stateMismatch) {
      try authorization.code(from: callback("code=abc&state=forged"))
    }
    #expect(throws: SpotifyAuthorization.CallbackError.stateMismatch) {
      try authorization.code(from: callback("code=abc"))
    }
    #expect(throws: SpotifyAuthorization.CallbackError.refused(reason: "access_denied")) {
      try authorization.code(from: callback("error=access_denied&state=expected"))
    }
    #expect(throws: SpotifyAuthorization.CallbackError.missingCode) {
      try authorization.code(from: callback("state=expected"))
    }
    #expect(throws: SpotifyAuthorization.CallbackError.stateMismatch) {
      try authorization.code(from: callback("code=abc&state=expected&state=forged"))
    }
    #expect(throws: SpotifyAuthorization.CallbackError.missingCode) {
      try authorization.code(from: callback("code=abc&code=def&state=expected"))
    }
    #expect(throws: SpotifyAuthorization.CallbackError.refused(reason: "invalid_callback")) {
      try authorization.code(from: callback("error=a&error=b&state=expected"))
    }
    let emptyState = SpotifyAuthorization(
      clientID: authorization.clientID, redirectURI: authorization.redirectURI,
      verifier: Self.verifier, state: "")
    #expect(throws: SpotifyAuthorization.CallbackError.stateMismatch) {
      try emptyState.code(from: callback("code=abc&state="))
    }
  }

  @Test func descriptionsRedactSecrets() {
    let tokens = SpotifyTokens(
      clientID: Self.validID, accessToken: "secret-access-token",
      refreshToken: "secret-refresh-token",
      expiresAt: Date(timeIntervalSinceReferenceDate: 0))
    for text in [String(describing: tokens), String(reflecting: tokens)] {
      #expect(!text.contains("secret-access-token"))
      #expect(!text.contains("secret-refresh-token"))
    }
    for text in [String(describing: authorization), String(reflecting: authorization)] {
      #expect(!text.contains(Self.verifier))
      #expect(!text.contains("expected"))
    }
  }

  @Test func tokenExchangeProvesPossessionOfVerifier() {
    let fields = authorization.tokenExchangeFields(code: "abc")
    #expect(fields["grant_type"] == "authorization_code")
    #expect(fields["code"] == "abc")
    #expect(fields["code_verifier"] == Self.verifier)
    #expect(fields["client_secret"] == nil)
  }

  #if os(macOS)
    @Test func everyAttemptUsesFreshSecrets() throws {
      let attempts = try (0..<2).map { _ in
        try SpotifyAuthorization(
          clientID: authorization.clientID, redirectURI: "app:/",
          random: SecureSpotifyRandomSource())
      }
      #expect(attempts[0].verifier != attempts[1].verifier)
      #expect(attempts[0].state != attempts[1].state)
      #expect((43...128).contains(attempts[0].verifier.count))
    }
  #endif

  @Test func tokenExpiresShortlyBeforeItsDeadline() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    let tokens = SpotifyTokens(
      clientID: Self.validID, accessToken: "a", refreshToken: "r", expiresAt: now + 3600)
    #expect(!tokens.isExpired(at: now))
    #expect(tokens.isExpired(at: now + 3550))
  }

  @Test func validatesClientID() {
    #expect(
      SpotifyClientID(rawValue: "  \(Self.validID.uppercased())\n")?.rawValue == Self.validID)
    for invalid in ["", "abc", Self.validID + "0", String(repeating: "g", count: 32)] {
      #expect(SpotifyClientID(rawValue: invalid) == nil)
    }
  }

  @MainActor
  @Test func clientIDIsStoredOnlyWhenValidAndCanBeRemoved() throws {
    let fixture = MediaFixture()
    try fixture.register()
    let id = SpotifyPlugin.manifest.id
    func settings() throws -> SpotifySettings {
      let plugin = try #require(fixture.hub.plugins.activePlugin(id) as? SpotifyPlugin)
      return try #require(plugin.settings)
    }
    func restart() {
      fixture.hub.plugins.setEnabled(false, for: id)
      fixture.hub.plugins.setEnabled(true, for: id)
    }

    try settings().clientIDText = Self.validID
    try settings().clientIDText = "typo"
    #expect(try settings().isClientIDInvalid)
    restart()
    #expect(try settings().clientIDText == Self.validID)

    try settings().clientIDText = ""
    restart()
    #expect(try settings().clientID == nil)
    #expect(try !settings().isClientIDInvalid)
  }
}
