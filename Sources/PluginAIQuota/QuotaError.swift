import Foundation

/// Why a poll failed. Descriptions are written for the user and never contain a secret.
enum QuotaError: Error, Hashable, Sendable, CustomStringConvertible {
  /// The provider is enabled but a required setting is empty. `String` says which.
  case notConfigured(String)
  case missingCredential
  /// The Keychain refused or could not read the credential. Retrying would only ask again.
  case keychain
  case unauthorized
  case forbidden
  case notFound
  /// `until` is when the service will answer again, if it said so.
  case rateLimited(until: Date?)
  /// `message` is the service's own explanation, already stripped of secrets and sanitized.
  case server(status: Int, message: String)
  case network
  case unreadableResponse
  case responseTooLarge
  /// The request would not go to the provider's fixed HTTPS host. Nothing was sent.
  case blockedRequest
  /// A local source has nothing to read, for example no session files.
  case noData(String)
  /// macOS refused to let the app read the folder the user chose.
  case accessDenied

  var description: String {
    switch self {
    case .notConfigured(let what): L10n.format("Set %@ in Settings › Plugins.", what)
    case .missingCredential: L10n.string("Save a key in Settings › Plugins.")
    case .keychain:
      L10n.string("Notch Hub could not read the key from the Keychain. Press Refresh to retry.")
    case .unauthorized:
      L10n.string("The service rejected the key. Save a new one in Settings › Plugins.")
    case .forbidden: L10n.string("The key may not read this. Check its permissions.")
    case .notFound:
      L10n.string("The service could not find the account, or the key may not see it.")
    case .rateLimited:
      L10n.string("The service is limiting requests. Notch Hub will retry automatically.")
    case .server(let status, let message):
      message.isEmpty ? L10n.format("The service answered with status %lld.", status) : message
    case .network: L10n.string("Could not reach the service.")
    case .unreadableResponse:
      L10n.string("The service sent a response this version does not understand.")
    case .responseTooLarge: L10n.string("The service sent more data than Notch Hub accepts.")
    case .blockedRequest:
      L10n.string("Notch Hub refused to send a request to an unexpected address.")
    case .noData(let reason): reason
    case .accessDenied:
      L10n.string("macOS does not let Notch Hub read that folder. Choose it again in Settings.")
    }
  }

  /// Retrying cannot fix these; polling stops until the user changes a setting or presses Refresh.
  var needsUserAction: Bool {
    switch self {
    case .notConfigured, .missingCredential, .keychain, .unauthorized, .blockedRequest,
      .accessDenied:
      true
    default: false
    }
  }
}

extension String {
  /// Removes every occurrence of `secret`, so an error message can never leak a key that a server
  /// echoed back. Redact before truncating, so a cut key cannot leave a readable fragment.
  func redactingSecret(_ secret: String) -> String {
    secret.isEmpty ? self : replacingOccurrences(of: secret, with: "•••")
  }

  /// Removes control and invisible formatting characters, which a server could use to disguise
  /// text in the notch.
  var quotaSanitized: String {
    var scalars = String.UnicodeScalarView()
    for scalar in unicodeScalars {
      switch scalar.properties.generalCategory {
      case .control where scalar != "\n" && scalar != "\t": continue
      case .format where scalar != "\u{200D}": continue
      default: scalars.append(scalar)
      }
    }
    return String(scalars)
  }

  func quotaTruncated(to limit: Int) -> String {
    guard let end = index(startIndex, offsetBy: limit, limitedBy: endIndex), end < endIndex else {
      return self
    }
    return self[..<end] + "…"
  }
}
