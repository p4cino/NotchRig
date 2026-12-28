import Foundation

/// Everything that can go wrong between the user pressing "Sign in" and the queue arriving.
///
/// The cases carry no text from the network, the browser callback or the Keychain: a message
/// that echoed one of them could leak a code, a token or a URL into the interface or a log.
enum SpotifyError: Error, Equatable, Sendable, CustomStringConvertible {
  // Sign-in
  case notConfigured
  case browserUnavailable
  case listenerUnavailable
  case timedOut
  /// The user declined in the browser.
  case accessDenied
  /// The browser callback was not the answer to this attempt, or Spotify refused the code.
  case authorizationFailed
  case randomUnavailable
  // Session
  case notConnected
  case clientIDChanged
  /// The refresh token no longer works. The tokens were removed; the user has to sign in again.
  case reauthorizationRequired
  case keychain
  // Requests
  case blockedRequest
  case network
  case rateLimited(retryAfter: TimeInterval?)
  case forbidden
  case server(status: Int)
  case malformedResponse
  case responseTooLarge

  /// Whether the stored session is unusable until the user signs in again.
  var requiresSignIn: Bool {
    switch self {
    case .notConnected, .clientIDChanged, .reauthorizationRequired: true
    default: false
    }
  }

  /// Whether asking again later can succeed without the user doing anything.
  var isTemporary: Bool {
    switch self {
    case .network, .rateLimited, .server, .timedOut: true
    default: false
    }
  }

  var description: String {
    switch self {
    case .notConfigured: "Add your Spotify Client ID in the plugin settings first."
    case .browserUnavailable: "The browser could not be opened."
    case .listenerUnavailable: "Notch Hub could not wait for Spotify on this Mac."
    case .timedOut: "Spotify did not answer in time. Try again."
    case .accessDenied: "Access was declined in Spotify."
    case .authorizationFailed: "Spotify did not complete the sign-in. Try again."
    case .randomUnavailable: "The system could not provide secure random numbers."
    case .notConnected: "Sign in to Spotify to see what plays next."
    case .clientIDChanged: "The Client ID changed. Sign in again."
    case .reauthorizationRequired: "Spotify ended the session. Sign in again."
    case .keychain: "Notch Hub could not use the Keychain for the Spotify session."
    case .blockedRequest: "A request outside Spotify was blocked."
    case .network: "Spotify could not be reached."
    case .rateLimited: "Spotify asked to slow down. The queue updates later."
    case .forbidden: "Spotify refused to share the queue."
    case .server: "Spotify had a problem. The queue updates later."
    case .malformedResponse: "Spotify sent an answer Notch Hub does not understand."
    case .responseTooLarge: "Spotify sent an unexpectedly large answer."
    }
  }
}
