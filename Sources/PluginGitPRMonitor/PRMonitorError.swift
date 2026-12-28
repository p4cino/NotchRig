import DevHubCore
import Foundation

/// Why a poll failed. Descriptions are written for the user and never contain the token.
enum PRMonitorError: UserFacingError, Hashable, Sendable {
  case missingToken
  /// The Keychain refused or could not read the token. Retrying would only ask again.
  case keychain
  /// The configured GitLab base URL is not a valid HTTPS origin.
  case invalidBaseURL
  /// Every `repositories` entry is malformed; polling anyway would watch all repositories.
  case invalidRepositories
  case unauthorized
  case forbidden
  case notFound
  /// `until` is when the provider will answer again, if it said so.
  case rateLimited(until: Date?)
  /// `message` is the server's own explanation, already sanitized and stripped of the token.
  case server(status: Int, message: String)
  case network
  case unreadableResponse

  var description: String {
    description(for: .github)
  }

  func description(for provider: PRProviderKind) -> String {
    let name = provider.title
    switch self {
    case .missingToken:
      return "Save a \(name) token in Settings › Plugins."
    case .keychain:
      return "Notch Hub could not read the token from the Keychain. Press Refresh to retry."
    case .invalidBaseURL:
      return "GitLab base URL must be a valid https:// host with no path, query, or credentials."
    case .invalidRepositories:
      return provider == .gitlab
        ? "None of the projects is written as group/project or group/subgroup/project. Fix them in Settings."
        : "None of the repositories is written as owner/name. Fix them in Settings."
    case .unauthorized:
      return "\(name) rejected the token. Save a new one in Settings › Plugins."
    case .forbidden:
      return "The token may not read this. Check its permissions."
    case .notFound:
      return "\(name) could not find it, or the token may not see it."
    case .rateLimited:
      return "\(name) is limiting requests. Notch Hub will retry automatically."
    case .server(let status, let message):
      return message.isEmpty ? "\(name) answered with status \(status)." : message
    case .network:
      return "Could not reach \(name)."
    case .unreadableResponse:
      return "\(name) sent a response this version does not understand."
    }
  }
}
