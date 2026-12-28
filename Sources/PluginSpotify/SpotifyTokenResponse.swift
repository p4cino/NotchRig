import Foundation

/// Strict reading of what the token endpoint returns.
enum SpotifyTokenResponse {
  private static let longestToken = 4096
  private static let longestLifetime = 86_400

  private struct Body: Decodable {
    let accessToken: String
    let tokenType: String
    let expiresIn: Int
    let refreshToken: String?

    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case tokenType = "token_type"
      case expiresIn = "expires_in"
      case refreshToken = "refresh_token"
    }
  }

  /// - Parameter previousRefreshToken: Kept when Spotify does not rotate it. Required for the
  ///   first sign-in, where the answer must contain one.
  static func parse(
    _ data: Data, clientID: SpotifyClientID, previousRefreshToken: String?, now: Date
  ) throws -> SpotifyTokens {
    guard let body = try? JSONDecoder().decode(Body.self, from: data),
      body.tokenType.lowercased() == "bearer",
      (1...longestLifetime).contains(body.expiresIn),
      isValid(token: body.accessToken)
    else { throw SpotifyError.malformedResponse }
    let refreshToken = body.refreshToken ?? previousRefreshToken
    guard let refreshToken, isValid(token: refreshToken) else {
      throw SpotifyError.malformedResponse
    }
    return SpotifyTokens(
      clientID: clientID.rawValue,
      accessToken: body.accessToken,
      refreshToken: refreshToken,
      expiresAt: now.addingTimeInterval(TimeInterval(body.expiresIn))
    )
  }

  /// A token goes into a header and a form: visible ASCII only, so nothing can add a header line
  /// or a form field.
  static func isValid(token: String) -> Bool {
    !token.isEmpty && token.utf8.count <= longestToken
      && token.utf8.allSatisfy { (0x21...0x7E).contains($0) }
  }
}
