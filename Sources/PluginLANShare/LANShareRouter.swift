import Foundation

public enum LANShareRouteDecision: Equatable, Sendable {
  case serveFile(isHead: Bool)
  case methodNotAllowed
  case notFound
}

/// Strictly routes only `GET /download/<token>` and `HEAD /download/<token>`.
///
/// Never resolves request targets against the filesystem. All mismatches (wrong path, traversal,
/// percent-encoding, query string, fragment, Host mismatch, wrong token) return uniform `.notFound`
/// so callers cannot probe route existence.
public enum LANShareRouter {
  public static let routePrefix = "/download/"

  public static func route(
    request: LANShareHTTPRequest,
    expectedToken: String,
    expectedHost: String? = nil,
    expectedPort: UInt16? = nil
  ) -> LANShareRouteDecision {
    if let expectedHost {
      // Fail closed: a Host check was requested, so the port must be known too.
      guard let expectedPort,
        isValidHost(request.headers["host"], expectedIP: expectedHost, expectedPort: expectedPort)
      else {
        return .notFound
      }
    }

    let target = request.target
    guard target.hasPrefix(routePrefix) else {
      return .notFound
    }

    let candidate = String(target.dropFirst(routePrefix.count))
    // Reject empty segment, extra slashes, percent-encoding, dots/traversal, backslashes, query
    // strings, fragments, and anything outside unpadded base64url.
    guard LANShareToken.isValidFormat(candidate) else {
      return .notFound
    }

    // Verify token in constant time BEFORE checking the HTTP method so non-GET probes with a
    // wrong token still receive uniform 404.
    guard LANShareToken.constantTimeEquals(expected: expectedToken, candidate: candidate) else {
      return .notFound
    }

    switch request.method {
    case "GET":
      return .serveFile(isHead: false)
    case "HEAD":
      return .serveFile(isHead: true)
    default:
      return .methodNotAllowed
    }
  }

  private static func isValidHost(
    _ rawHost: String?,
    expectedIP: String,
    expectedPort: UInt16
  ) -> Bool {
    guard let rawHost else { return false }
    if rawHost == "\(expectedIP):\(expectedPort)" {
      return true
    }
    if expectedPort == 80 && rawHost == expectedIP {
      return true
    }
    return false
  }
}
