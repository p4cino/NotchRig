import Foundation
import OAuthLoopback

// Thin Cloud Upload adapters delegating PKCE, SHA-256, encoding, and constant-time comparison
// to the shared `OAuthLoopback` module.

/// Source of cryptographically secure random bytes.
protocol CloudOAuthRandomSource: Sendable {
  func bytes(count: Int) -> [UInt8]
}

/// `SystemRandomNumberGenerator` is cryptographically secure on every supported platform.
struct CloudOAuthSystemRandomSource: CloudOAuthRandomSource {
  private let system = OAuthSystemRandomSource()

  func bytes(count: Int) -> [UInt8] {
    (try? system.randomBytes(count: count)) ?? []
  }
}

private struct CloudOAuthRandomAdapter: OAuthRandomSource {
  let source: any CloudOAuthRandomSource

  func randomBytes(count: Int) throws -> [UInt8] {
    source.bytes(count: count)
  }
}

/// One PKCE pair. The verifier never leaves the Mac except in the token request of this attempt.
struct CloudOAuthPKCE: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// 32 random bytes encode to 43 base64url characters, the minimum RFC 7636 allows.
  static let verifierByteCount = OAuthPKCE.minimumVerifierByteCount
  static let stateByteCount = 24

  private let pair: OAuthPKCE

  var verifier: String { pair.verifier }
  var challenge: String { pair.challenge }

  init(random: any CloudOAuthRandomSource) {
    let adapter = CloudOAuthRandomAdapter(source: random)
    if let pair = try? OAuthPKCE(verifierByteCount: Self.verifierByteCount, random: adapter) {
      self.pair = pair
    } else {
      self.pair = OAuthPKCE(
        verifier: OAuthEncoding.base64URL(random.bytes(count: Self.verifierByteCount)))
    }
  }

  init(verifier: String) {
    self.pair = OAuthPKCE(verifier: verifier)
  }

  static func makeState(random: any CloudOAuthRandomSource) -> String {
    let adapter = CloudOAuthRandomAdapter(source: random)
    if let state = try? OAuthPKCE.makeState(byteCount: stateByteCount, random: adapter) {
      return state
    }
    return OAuthEncoding.base64URL(random.bytes(count: stateByteCount))
  }

  var description: String { "CloudOAuthPKCE(<redacted>)" }
  var debugDescription: String { description }
}

typealias CloudOAuthEncoding = OAuthEncoding
typealias CloudOAuthSHA256 = OAuthSHA256
