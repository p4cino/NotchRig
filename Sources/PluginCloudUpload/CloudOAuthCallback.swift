import Foundation

/// What the browser delivered to the loopback redirect, after the `state` was checked.
enum CloudOAuthCallback: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  case code(String)
  /// The user (or the provider) refused.
  case denied

  var description: String {
    switch self {
    case .code: "CloudOAuthCallback.code(<redacted>)"
    case .denied: "CloudOAuthCallback.denied"
    }
  }

  var debugDescription: String { description }
}

/// Reads the redirect URL that the shared loopback listener hands over. The listener has already
/// checked the method, the path and the `Host` of the request; this checks what is plugin-specific:
/// the `state` of this attempt and the shape of the code. Pure, so every rejection is unit-tested.
enum CloudOAuthCallbackParser {
  static let maximumCodeLength = 2048

  /// Whether the URL carries exactly one `state` and it is the one of this attempt. A request that
  /// fails this is not an answer to the attempt, whatever else it contains: the listener answers it
  /// with an error page and keeps waiting.
  static func hasMatchingState(_ url: URL, expectedState: String) -> Bool {
    guard !expectedState.isEmpty,
      let state = uniqueValue("state", in: items(of: url)).value
    else { return false }
    return CloudOAuthEncoding.constantTimeEquals(state, expectedState)
  }

  /// The code (or the refusal) of a redirect whose state matched.
  static func callback(from url: URL) throws -> CloudOAuthCallback {
    let items = items(of: url)
    let error = uniqueValue("error", in: items)
    let code = uniqueValue("code", in: items)
    if error.isDuplicate || code.isDuplicate { throw CloudUploadError.oauthCallbackInvalid }
    if error.value != nil { return .denied }
    guard let value = code.value, !value.isEmpty, value.utf8.count <= maximumCodeLength,
      value.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E })
    else { throw CloudUploadError.oauthCallbackInvalid }
    return .code(value)
  }

  private static func items(of url: URL) -> [URLQueryItem] {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
  }

  private static func uniqueValue(
    _ name: String, in items: [URLQueryItem]
  ) -> (value: String?, isDuplicate: Bool) {
    let matches = items.filter { $0.name == name }
    if matches.count > 1 { return (nil, true) }
    return (matches.first?.value, false)
  }
}
