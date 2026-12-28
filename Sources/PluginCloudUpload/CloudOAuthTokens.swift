import Foundation

/// Access token, refresh token and expiry of one OAuth connection. The only place these live at
/// rest is a single Keychain item, written and read as one JSON document.
struct CloudOAuthTokenSet: Hashable, Sendable, Codable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  var accessToken: String
  var refreshToken: String?
  var expiresAt: Date

  private enum CodingKeys: String, CodingKey {
    case version
    case accessToken = "access_token"
    case refreshToken = "refresh_token"
    case expiresAt = "expires_at"
  }

  init(accessToken: String, refreshToken: String?, expiresAt: Date) {
    self.accessToken = accessToken
    self.refreshToken = refreshToken
    self.expiresAt = expiresAt
  }

  /// Strict: unknown version, bad tokens or a non-finite expiry make the whole item unreadable.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    guard try container.decode(Int.self, forKey: .version) == 1 else {
      throw CloudUploadError.unreadableResponse
    }
    let access = try container.decode(String.self, forKey: .accessToken)
    let refresh = try container.decodeIfPresent(String.self, forKey: .refreshToken)
    let expiry = try container.decode(Double.self, forKey: .expiresAt)
    guard CloudUploadTokenValidator.validate(access) != nil, expiry.isFinite,
      refresh.map({ CloudUploadTokenValidator.validate($0) != nil }) ?? true
    else { throw CloudUploadError.unreadableResponse }
    self.init(
      accessToken: access, refreshToken: refresh, expiresAt: Date(timeIntervalSince1970: expiry))
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(1, forKey: .version)
    try container.encode(accessToken, forKey: .accessToken)
    try container.encodeIfPresent(refreshToken, forKey: .refreshToken)
    try container.encode(expiresAt.timeIntervalSince1970, forKey: .expiresAt)
  }

  var description: String { "CloudOAuthTokenSet(<redacted>)" }
  var debugDescription: String { description }
}

/// What to do with a stored token set before a request is sent. Pure.
enum CloudOAuthRefreshPolicy {
  enum Decision: Equatable, Sendable {
    case useAsIs
    case refresh
    /// Expired and there is no refresh token: only a new sign-in helps.
    case reconnect
  }

  static func decision(
    for tokens: CloudOAuthTokenSet,
    now: Date,
    skew: TimeInterval = CloudUploadConstants.oauthRefreshSkew
  ) -> Decision {
    guard tokens.expiresAt.timeIntervalSince(now) <= skew else { return .useAsIs }
    return tokens.refreshToken == nil ? .reconnect : .refresh
  }
}

/// Strict parser for the JSON that a token endpoint returns.
enum CloudOAuthTokenResponse {
  /// A provider that lists more than a week is not one we know; refuse rather than trust it.
  static let maximumLifetime: TimeInterval = 7 * 24 * 3600

  private struct Wire: Decodable {
    let accessToken: String
    let tokenType: String
    let expiresIn: Double
    let refreshToken: String?
    let scope: String?

    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case tokenType = "token_type"
      case expiresIn = "expires_in"
      case refreshToken = "refresh_token"
      case scope
    }
  }

  /// - Parameters:
  ///   - previous: the set being refreshed; its refresh token is kept when the answer has none.
  ///   - requireRefreshToken: the first exchange asked for offline access, so it must return one.
  static func parse(
    _ data: Data,
    provider: CloudProviderID,
    now: Date,
    previous: CloudOAuthTokenSet?,
    requireRefreshToken: Bool
  ) throws -> CloudOAuthTokenSet {
    guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
      wire.tokenType.lowercased() == "bearer",
      CloudUploadTokenValidator.validate(wire.accessToken) != nil,
      wire.expiresIn.isFinite, wire.expiresIn >= 1, wire.expiresIn <= maximumLifetime
    else { throw CloudUploadError.unreadableResponse }

    if let refresh = wire.refreshToken, CloudUploadTokenValidator.validate(refresh) == nil {
      throw CloudUploadError.unreadableResponse
    }
    if let scope = wire.scope {
      let granted = Set(scope.split(separator: " ").map(String.init))
      guard Set(provider.oauthScopes).isSubset(of: granted) else {
        throw CloudUploadError.oauthInsufficientScope(provider)
      }
    }
    let refreshToken = wire.refreshToken ?? previous?.refreshToken
    if requireRefreshToken && wire.refreshToken == nil {
      throw CloudUploadError.unreadableResponse
    }
    return CloudOAuthTokenSet(
      accessToken: wire.accessToken,
      refreshToken: refreshToken,
      expiresAt: now.addingTimeInterval(wire.expiresIn)
    )
  }

  /// Reads only the `error` field and maps it to a known code; the description is never used.
  static func errorCode(from data: Data) -> CloudOAuthErrorCode {
    struct Wire: Decodable { let error: String? }
    guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return .other }
    return CloudOAuthErrorCode(serverValue: wire.error)
  }
}
