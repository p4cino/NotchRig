import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Token, refresh and revoke requests over `CloudUploadHTTPClient`. Every URL is pinned to the
/// provider's own OAuth hosts, redirects are refused by the transport, and no error carries a code,
/// token, verifier or response text.
struct CloudOAuthClient: Sendable {
  let http: any CloudUploadHTTPClient

  func exchangeCode(
    provider: CloudProviderID,
    clientID: String,
    clientSecret: String?,
    code: String,
    verifier: String,
    redirectURI: String,
    now: Date
  ) async throws -> CloudOAuthTokenSet {
    let fields = CloudOAuthRequests.codeExchangeFields(
      clientID: clientID, clientSecret: clientSecret, code: code, verifier: verifier,
      redirectURI: redirectURI)
    let data = try await tokenRequest(
      provider: provider, fields: fields)
    return try CloudOAuthTokenResponse.parse(
      data, provider: provider, now: now, previous: nil, requireRefreshToken: true)
  }

  func refresh(
    provider: CloudProviderID,
    clientID: String,
    clientSecret: String?,
    tokens: CloudOAuthTokenSet,
    now: Date
  ) async throws -> CloudOAuthTokenSet {
    guard let refreshToken = tokens.refreshToken else {
      throw CloudUploadError.oauthReconnectRequired(provider)
    }
    let fields = CloudOAuthRequests.refreshFields(
      clientID: clientID, clientSecret: clientSecret, refreshToken: refreshToken)
    do {
      let data = try await tokenRequest(
        provider: provider, fields: fields)
      return try CloudOAuthTokenResponse.parse(
        data, provider: provider, now: now, previous: tokens, requireRefreshToken: false)
    } catch CloudUploadError.oauthRejected(.invalidGrant) {
      throw CloudUploadError.oauthReconnectRequired(provider)
    }
  }

  /// Best effort: the local tokens are deleted whatever this returns, so it never throws.
  func revoke(provider: CloudProviderID, tokens: CloudOAuthTokenSet) async {
    var request = URLRequest(url: provider.oauthRevokeURL)
    request.httpMethod = "POST"
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("NotchHub", forHTTPHeaderField: "User-Agent")
    let body: Data
    switch provider {
    case .googleDrive:
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      body = CloudOAuthEncoding.formBody(["token": tokens.refreshToken ?? tokens.accessToken])
    case .dropbox:
      request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
      body = Data()
    }
    _ = try? await CloudUploadHTTPSecurity.validatedSend(
      using: http, request: request, body: body, allowedHosts: provider.oauthEndpointHosts)
  }

  private func tokenRequest(
    provider: CloudProviderID,
    fields: [String: String]
  ) async throws -> Data {
    var request = URLRequest(url: provider.oauthTokenURL)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("NotchHub", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await CloudUploadHTTPSecurity.validatedSend(
      using: http, request: request, body: CloudOAuthEncoding.formBody(fields),
      allowedHosts: provider.oauthEndpointHosts)
    switch response.statusCode {
    case 200:
      return data
    case 300..<400:
      throw CloudUploadError.blockedRequest
    case 429:
      throw CloudUploadError.rateLimited
    case 400..<500:
      throw CloudUploadError.oauthRejected(CloudOAuthTokenResponse.errorCode(from: data))
    default:
      throw CloudUploadError.server(status: response.statusCode, message: "")
    }
  }
}
