import Foundation

/// One attempt to sign in with the Authorization Code flow with PKCE (RFC 7636).
///
/// Covers the parts that need no network or browser: building the requests and checking the
/// answer. Opening the browser and sending the requests is the job of a future `SpotifyQueue`.
struct SpotifyAuthorization: Sendable {
  enum CallbackError: Error, Equatable {
    /// The callback does not belong to this attempt.
    case stateMismatch
    case refused(reason: String)
    case missingCode
  }

  static let tokenEndpoint = "https://accounts.spotify.com/api/token"
  static let scopes = ["user-read-playback-state", "user-modify-playback-state"]
  private static let authorizeEndpoint = "https://accounts.spotify.com/authorize"
  private static let unreservedCharacters = Array(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  let clientID: SpotifyClientID
  let redirectURI: String
  let verifier: String
  let state: String

  init(clientID: SpotifyClientID, redirectURI: String) {
    self.init(
      clientID: clientID,
      redirectURI: redirectURI,
      verifier: Self.randomText(length: 64),
      state: Self.randomText(length: 32)
    )
  }

  init(clientID: SpotifyClientID, redirectURI: String, verifier: String, state: String) {
    self.clientID = clientID
    self.redirectURI = redirectURI
    self.verifier = verifier
    self.state = state
  }

  /// The page on which the user grants access.
  func authorizationURL(sha256: (Data) -> Data) -> URL? {
    var components = URLComponents(string: Self.authorizeEndpoint)
    components?.queryItems = [
      URLQueryItem(name: "client_id", value: clientID.rawValue),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "code_challenge", value: codeChallenge(sha256: sha256)),
    ]
    return components?.url
  }

  /// Extracts the authorization code from the redirect.
  func code(from callback: URL) throws -> String {
    guard !state.isEmpty else { throw CallbackError.stateMismatch }
    let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func uniqueValue(_ name: String) -> (value: String?, duplicate: Bool) {
      let matches = items.filter { $0.name == name }
      guard !matches.isEmpty else { return (nil, false) }
      guard matches.count == 1 else { return (nil, true) }
      return (matches[0].value, false)
    }
    let callbackState = uniqueValue("state")
    guard !callbackState.duplicate,
      let receivedState = callbackState.value,
      Self.constantTimeEquals(receivedState, state)
    else {
      throw CallbackError.stateMismatch
    }
    let errorParam = uniqueValue("error")
    if errorParam.duplicate {
      throw CallbackError.refused(reason: "invalid_callback")
    }
    if let reason = errorParam.value {
      throw CallbackError.refused(reason: reason)
    }
    let codeParam = uniqueValue("code")
    guard !codeParam.duplicate, let code = codeParam.value, !code.isEmpty else {
      throw CallbackError.missingCode
    }
    return code
  }

  /// Form fields that exchange `code` for tokens at `tokenEndpoint`.
  func tokenExchangeFields(code: String) -> [String: String] {
    [
      "grant_type": "authorization_code",
      "code": code,
      "redirect_uri": redirectURI,
      "client_id": clientID.rawValue,
      "code_verifier": verifier,
    ]
  }

  func codeChallenge(sha256: (Data) -> Data) -> String {
    sha256(Data(verifier.utf8)).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
    let left = Array(lhs.utf8)
    let right = Array(rhs.utf8)
    guard left.count == right.count else { return false }
    var diff: UInt8 = 0
    for (a, b) in zip(left, right) {
      diff |= a ^ b
    }
    return diff == 0
  }

  /// The system generator is cryptographically secure.
  private static func randomText(length: Int) -> String {
    String((0..<length).compactMap { _ in unreservedCharacters.randomElement() })
  }
}

extension SpotifyAuthorization: CustomStringConvertible, CustomDebugStringConvertible {
  var description: String {
    "SpotifyAuthorization(clientID: \(clientID.rawValue), redirectURI: \(redirectURI))"
  }

  var debugDescription: String { description }
}

#if canImport(CryptoKit)
  import CryptoKit

  extension SpotifyAuthorization {
    func authorizationURL() -> URL? {
      authorizationURL { Data(SHA256.hash(data: $0)) }
    }
  }
#endif
