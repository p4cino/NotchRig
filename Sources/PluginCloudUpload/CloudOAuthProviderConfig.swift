import Foundation

// Endpoints, scopes and request builders of the OAuth 2.0 Authorization Code + PKCE flow
// (RFC 6749, RFC 7636, RFC 8252 loopback redirect). Pure: no network, no browser, no Keychain.

/// OAuth `error` values that are safe to show. Anything else collapses to `.other`, so server text
/// never reaches the UI.
public enum CloudOAuthErrorCode: String, Hashable, Sendable, CustomStringConvertible {
  case invalidRequest = "invalid_request"
  case invalidClient = "invalid_client"
  case invalidGrant = "invalid_grant"
  case unauthorizedClient = "unauthorized_client"
  case unsupportedGrantType = "unsupported_grant_type"
  case invalidScope = "invalid_scope"
  case other

  init(serverValue: String?) {
    self = serverValue.flatMap(Self.init(rawValue:)) ?? .other
  }

  public var description: String {
    switch self {
    case .invalidClient, .unauthorizedClient:
      L10n.string(
        "The provider rejected your client ID. Check it (and, for a Google Desktop app, the client secret)."
      )
    case .invalidGrant:
      L10n.string(
        "The provider rejected the sign-in or refresh token. Press Connect to sign in again.")
    case .invalidRequest, .unsupportedGrantType, .invalidScope:
      L10n.string(
        "The provider rejected the sign-in request. Check that your app registration matches the setup notes."
      )
    case .other:
      L10n.string("The provider refused the sign-in request.")
    }
  }
}

extension CloudProviderID {
  /// Page that the browser opens. The app never contacts it.
  var oauthAuthorizeURL: URL {
    switch self {
    case .googleDrive: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    case .dropbox: URL(string: "https://www.dropbox.com/oauth2/authorize")!
    }
  }

  var oauthTokenURL: URL {
    switch self {
    case .googleDrive: URL(string: "https://oauth2.googleapis.com/token")!
    case .dropbox: URL(string: "https://api.dropboxapi.com/oauth2/token")!
    }
  }

  var oauthRevokeURL: URL {
    switch self {
    case .googleDrive: URL(string: "https://oauth2.googleapis.com/revoke")!
    case .dropbox: URL(string: "https://api.dropboxapi.com/2/auth/token/revoke")!
    }
  }

  /// Hosts on which the browser may be asked to sign in.
  var oauthAuthorizeHosts: Set<String> {
    switch self {
    case .googleDrive: ["accounts.google.com"]
    case .dropbox: ["www.dropbox.com"]
    }
  }

  /// Hosts that the app itself sends token, refresh and revoke requests to.
  var oauthEndpointHosts: Set<String> {
    switch self {
    case .googleDrive: ["oauth2.googleapis.com"]
    case .dropbox: ["api.dropboxapi.com", "api.dropbox.com"]
    }
  }

  /// Minimal scopes: Drive only sees files this app created; Dropbox can write a file and link it.
  var oauthScopes: [String] {
    switch self {
    case .googleDrive: ["https://www.googleapis.com/auth/drive.file"]
    case .dropbox: ["files.content.write", "sharing.write"]
    }
  }

  /// Provider-specific parameters that request a refresh token.
  var oauthExtraAuthorizeParameters: [(name: String, value: String)] {
    switch self {
    case .googleDrive: [("access_type", "offline"), ("prompt", "consent")]
    case .dropbox: [("token_access_type", "offline")]
    }
  }

  /// Google issues a client secret even to a "Desktop app" client and its token endpoint asks for
  /// it. The user may enter their own; it lives in the Keychain and is never shipped in the app.
  var acceptsOAuthClientSecret: Bool { self == .googleDrive }

  /// One-paragraph setup hint shown next to the client ID field.
  var oauthSetupNote: String {
    switch self {
    case .googleDrive:
      L10n.string(
        "Create your own OAuth client of type “Desktop app” in Google Cloud Console and enable the Drive API. Google lists the client secret next to it; paste it too if the sign-in is refused."
      )
    case .dropbox:
      L10n.string(
        "Create your own app in the Dropbox App Console with the files.content.write and sharing.write permissions, and add http://127.0.0.1/callback as a redirect URI."
      )
    }
  }
}

/// Validates the user's own client ID before it is placed in a URL or request.
enum CloudOAuthClientIDValidator {
  static let maximumLength = 256

  /// Returns the trimmed client ID, or `nil` when it is empty, too long or not printable ASCII.
  static func validate(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= maximumLength else { return nil }
    guard trimmed.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }) else { return nil }
    return trimmed
  }
}

enum CloudOAuthRequests {
  /// The browser URL. Returns `nil` unless it is HTTPS on the provider's authorization host.
  static func authorizationURL(
    provider: CloudProviderID,
    clientID: String,
    redirectURI: String,
    state: String,
    codeChallenge: String
  ) -> URL? {
    var parameters: [(String, String)] = [
      ("client_id", clientID),
      ("redirect_uri", redirectURI),
      ("response_type", "code"),
      ("scope", provider.oauthScopes.joined(separator: " ")),
      ("state", state),
      ("code_challenge", codeChallenge),
      ("code_challenge_method", "S256"),
    ]
    parameters.append(
      contentsOf: provider.oauthExtraAuthorizeParameters.map { ($0.name, $0.value) })
    let query = parameters.map { name, value in
      "\(CloudOAuthEncoding.formEscape(name))=\(CloudOAuthEncoding.formEscape(value))"
    }.joined(separator: "&")
    guard
      let url = URL(string: provider.oauthAuthorizeURL.absoluteString + "?" + query),
      CloudUploadHTTPSecurity.isAllowedURL(url, allowedHosts: provider.oauthAuthorizeHosts)
    else { return nil }
    return url
  }

  static func codeExchangeFields(
    clientID: String,
    clientSecret: String?,
    code: String,
    verifier: String,
    redirectURI: String
  ) -> [String: String] {
    var fields = [
      "grant_type": "authorization_code",
      "code": code,
      "redirect_uri": redirectURI,
      "client_id": clientID,
      "code_verifier": verifier,
    ]
    if let clientSecret { fields["client_secret"] = clientSecret }
    return fields
  }

  static func refreshFields(
    clientID: String,
    clientSecret: String?,
    refreshToken: String
  ) -> [String: String] {
    var fields = [
      "grant_type": "refresh_token",
      "refresh_token": refreshToken,
      "client_id": clientID,
    ]
    if let clientSecret { fields["client_secret"] = clientSecret }
    return fields
  }
}
