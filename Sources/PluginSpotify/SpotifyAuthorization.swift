import Foundation

/// One attempt to sign in with the Authorization Code flow with PKCE (RFC 7636).
///
/// Covers the parts that need no network or browser: building the requests and checking the
/// answer. Opening the browser, listening for the redirect and sending the requests belong to
/// `SpotifyQueueModel` and its injected services.
struct SpotifyAuthorization: Sendable {
  enum CallbackError: Error, Equatable {
    /// The callback does not belong to this attempt.
    case stateMismatch
    case refused(reason: String)
    case missingCode
  }

  static let tokenEndpoint = "https://accounts.spotify.com/api/token"
  /// What reading the queue needs, and nothing that changes playback.
  static let scopes = ["user-read-playback-state", "user-read-currently-playing"]
  private static let authorizeEndpoint = SpotifyEndpoint.authorize

  let clientID: SpotifyClientID
  let redirectURI: String
  let verifier: String
  let state: String

  /// Draws a fresh verifier (512 bits) and state (256 bits) from `random`.
  init(
    clientID: SpotifyClientID, redirectURI: String, random: any SpotifyRandomSource
  ) throws {
    self.init(
      clientID: clientID,
      redirectURI: redirectURI,
      verifier: try Self.randomText(byteCount: 64, from: random),
      state: try Self.randomText(byteCount: 32, from: random)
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

  /// Whether the callback carries exactly one `state` and it is the one of this attempt. A request
  /// that fails this is not an answer to the attempt, whatever else it contains.
  func hasMatchingState(_ callback: URL) -> Bool {
    guard !state.isEmpty,
      let receivedState = Self.uniqueValue("state", in: Self.items(of: callback)).value
    else { return false }
    return Self.constantTimeEquals(receivedState, state)
  }

  /// Extracts the authorization code from the redirect.
  func code(from callback: URL) throws -> String {
    guard hasMatchingState(callback) else { throw CallbackError.stateMismatch }
    let items = Self.items(of: callback)
    let errorParam = Self.uniqueValue("error", in: items)
    if errorParam.duplicate {
      throw CallbackError.refused(reason: "invalid_callback")
    }
    if let reason = errorParam.value {
      throw CallbackError.refused(reason: reason)
    }
    let codeParam = Self.uniqueValue("code", in: items)
    guard !codeParam.duplicate, let code = codeParam.value, !code.isEmpty else {
      throw CallbackError.missingCode
    }
    return code
  }

  private static func items(of callback: URL) -> [URLQueryItem] {
    URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
  }

  private static func uniqueValue(
    _ name: String, in items: [URLQueryItem]
  ) -> (value: String?, duplicate: Bool) {
    let matches = items.filter { $0.name == name }
    guard !matches.isEmpty else { return (nil, false) }
    guard matches.count == 1 else { return (nil, true) }
    return (matches[0].value, false)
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
    Self.base64URL(sha256(Data(verifier.utf8)))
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

  /// Unpadded base64url of `byteCount` random bytes: only unreserved characters (RFC 7636), and
  /// no bias from mapping bytes to a smaller alphabet.
  private static func randomText(
    byteCount: Int, from random: any SpotifyRandomSource
  ) throws -> String {
    let bytes = try random.randomBytes(count: byteCount)
    guard bytes.count == byteCount, bytes.contains(where: { $0 != 0 }) else {
      throw SpotifyError.randomUnavailable
    }
    return base64URL(Data(bytes))
  }

  static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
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

/// Cryptographically secure random bytes for the PKCE verifier and the `state`.
///
/// The app implements it with `SecRandomCopyBytes`. There is deliberately no fallback to another
/// generator: when this fails, the sign-in does not start.
protocol SpotifyRandomSource: Sendable {
  func randomBytes(count: Int) throws -> [UInt8]
}
