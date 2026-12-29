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
      return L10n.format("Save a %@ token in Settings › Plugins.", name)
    case .keychain:
      return L10n.string(
        "Notch Hub could not read the token from the Keychain. Press Refresh to retry.")
    case .invalidBaseURL:
      return L10n.string(
        "GitLab base URL must be a valid https:// host with no path, query, or credentials.")
    case .invalidRepositories:
      return provider == .gitlab
        ? L10n.string(
          "None of the projects is written as group/project or group/subgroup/project. Fix them in Settings."
        )
        : L10n.string(
          "None of the repositories is written as owner/name. Fix them in Settings.")
    case .unauthorized:
      return L10n.format("%@ rejected the token. Save a new one in Settings › Plugins.", name)
    case .forbidden:
      return L10n.string("The token may not read this. Check its permissions.")
    case .notFound:
      return L10n.format("%@ could not find it, or the token may not see it.", name)
    case .rateLimited:
      return L10n.format("%@ is limiting requests. Notch Hub will retry automatically.", name)
    case .server(let status, let message):
      return message.isEmpty
        ? L10n.format("%1$@ answered with status %2$lld.", name, status) : message
    case .network:
      return L10n.format("Could not reach %@.", name)
    case .unreadableResponse:
      return L10n.format("%@ sent a response this version does not understand.", name)
    }
  }
}
