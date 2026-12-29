import Foundation

/// Why a request to Slack failed. Descriptions are written for the user and never contain the
/// token, a URL, a header or text that Slack sent.
enum SlackError: Error, Hashable, Sendable, CustomStringConvertible {
  case missingToken
  /// The Keychain refused or could not read the token. Retrying would only ask again.
  case keychain
  /// Slack does not accept the token any more (revoked, deactivated, expired).
  case unauthorized
  /// The token lacks a scope this feature needs.
  case missingScope
  /// The workspace refuses this kind of token or this action.
  case forbidden
  /// `until` is when Slack will answer again, if it said so.
  case rateLimited(until: Date?)
  /// A Slack error code. Only lowercase letters and underscores survive, so it cannot carry
  /// anything else.
  case api(code: String)
  case server(status: Int)
  case network
  case unreadableResponse
  case responseTooLarge
  /// The request would not go to `https://slack.com/api/`. Nothing was sent.
  case blockedRequest

  var description: String {
    switch self {
    case .missingToken: L10n.string("Save a Slack user token in Settings › Plugins.")
    case .keychain:
      L10n.string(
        "Notch Hub could not read the token from the Keychain. Press Refresh to retry.")
    case .unauthorized:
      L10n.string("Slack rejected the token. Save a new one in Settings › Plugins.")
    case .missingScope:
      L10n.string(
        "The token lacks a permission. It needs search:read, users:read, users.profile:write and users:write."
      )
    case .forbidden:
      L10n.string("Slack refused the request. The workspace may not allow user tokens.")
    case .rateLimited:
      L10n.string("Slack is limiting requests. Notch Hub will retry automatically.")
    case .api(let code): L10n.format("Slack answered with the error “%@”.", code)
    case .server(let status): L10n.format("Slack answered with status %lld.", status)
    case .network: L10n.string("Could not reach Slack.")
    case .unreadableResponse:
      L10n.string("Slack sent a response this version does not understand.")
    case .responseTooLarge: L10n.string("Slack sent more data than Notch Hub accepts.")
    case .blockedRequest:
      L10n.string("Notch Hub refused to send a request to an unexpected address.")
    }
  }

  /// Retrying cannot fix these: polling stops until the user saves a token or presses Refresh.
  var needsUserAction: Bool {
    switch self {
    case .missingToken, .keychain, .unauthorized, .missingScope, .forbidden, .blockedRequest:
      true
    default: false
    }
  }

  /// Maps the `error` string of a Slack response that has `ok: false`.
  static func from(code: String) -> SlackError {
    switch code {
    case "invalid_auth", "not_authed", "token_revoked", "token_expired", "account_inactive",
      "no_permission_token":
      return .unauthorized
    case "missing_scope":
      return .missingScope
    case "not_allowed_token_type", "access_denied", "restricted_action", "team_access_not_granted",
      "org_login_required", "ekm_access_denied", "enterprise_is_restricted", "is_bot",
      "user_is_restricted", "permission_denied":
      return .forbidden
    case "ratelimited", "rate_limited":
      return .rateLimited(until: nil)
    default:
      let safe =
        code.utf8.count <= 40 && code.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F }
      return .api(code: safe && !code.isEmpty ? code : "unknown")
    }
  }
}
