import DevHubCore
import Foundation

/// Why a poll failed. Descriptions are written for the user and never contain the token.
enum PRMonitorError: UserFacingError, Hashable, Sendable {
  case missingToken
  /// The Keychain refused or could not read the token. Retrying would only ask again.
  case keychain
  /// Every `repositories` entry is malformed; polling anyway would watch all repositories.
  case invalidRepositories
  case unauthorized
  case forbidden
  case notFound
  /// `until` is when GitHub will answer again, if it said so.
  case rateLimited(until: Date?)
  /// `message` is GitHub's own explanation, already sanitized and stripped of the token.
  case server(status: Int, message: String)
  case network
  case unreadableResponse

  var description: String {
    switch self {
    case .missingToken: "Save a GitHub token in Settings › Plugins."
    case .keychain: "Notch Hub could not read the token from the Keychain. Press Refresh to retry."
    case .invalidRepositories:
      "None of the repositories is written as owner/name. Fix them in Settings."
    case .unauthorized: "GitHub rejected the token. Save a new one in Settings › Plugins."
    case .forbidden: "The token may not read this. Check its permissions."
    case .notFound: "GitHub could not find it, or the token may not see it."
    case .rateLimited: "GitHub is limiting requests. Notch Hub will retry automatically."
    case .server(let status, let message):
      message.isEmpty ? "GitHub answered with status \(status)." : message
    case .network: "Could not reach GitHub."
    case .unreadableResponse: "GitHub sent a response this version does not understand."
    }
  }
}
