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
    case .notConfigured: L10n.string("Add your Spotify Client ID in the plugin settings first.")
    case .browserUnavailable: L10n.string("The browser could not be opened.")
    case .listenerUnavailable: L10n.string("Notch Hub could not wait for Spotify on this Mac.")
    case .timedOut: L10n.string("Spotify did not answer in time. Try again.")
    case .accessDenied: L10n.string("Access was declined in Spotify.")
    case .authorizationFailed: L10n.string("Spotify did not complete the sign-in. Try again.")
    case .randomUnavailable: L10n.string("The system could not provide secure random numbers.")
    case .notConnected: L10n.string("Sign in to Spotify to see what plays next.")
    case .clientIDChanged: L10n.string("The Client ID changed. Sign in again.")
    case .reauthorizationRequired: L10n.string("Spotify ended the session. Sign in again.")
    case .keychain: L10n.string("Notch Hub could not use the Keychain for the Spotify session.")
    case .blockedRequest: L10n.string("A request outside Spotify was blocked.")
    case .network: L10n.string("Spotify could not be reached.")
    case .rateLimited: L10n.string("Spotify asked to slow down. The queue updates later.")
    case .forbidden: L10n.string("Spotify refused to share the queue.")
    case .server: L10n.string("Spotify had a problem. The queue updates later.")
    case .malformedResponse: L10n.string("Spotify sent an answer Notch Hub does not understand.")
    case .responseTooLarge: L10n.string("Spotify sent an unexpectedly large answer.")
    }
  }
}
