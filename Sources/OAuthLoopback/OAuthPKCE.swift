import Foundation
import NotchSHA256

// Pure-Swift PKCE (RFC 7636), FIPS 180-4 SHA-256, RFC 4648 §5 base64url,
// `application/x-www-form-urlencoded` encoding, and constant-time string comparison.
// Shared by plugins using loopback OAuth flows (Cloud Upload, Spotify) with identical behavior
// on macOS and Linux.

/// Source of cryptographically secure random bytes.
public protocol OAuthRandomSource: Sendable {
  func randomBytes(count: Int) throws -> [UInt8]
}

/// `SystemRandomNumberGenerator` is cryptographically secure on every supported platform.
public struct OAuthSystemRandomSource: OAuthRandomSource {
  public init() {}

  public func randomBytes(count: Int) throws -> [UInt8] {
    guard count > 0 else { return [] }
    var generator = SystemRandomNumberGenerator()
    return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
  }
}

public enum OAuthPKCEError: Error, Equatable, Sendable {
  case randomUnavailable
}

/// One PKCE pair (RFC 7636). The verifier never leaves the device except in the token request.
public struct OAuthPKCE: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// 32 random bytes encode to 43 base64url characters, the minimum RFC 7636 allows.
  public static let minimumVerifierByteCount = 32

  public let verifier: String
  public let challenge: String

  public init(verifierByteCount: Int = 32, random: any OAuthRandomSource) throws {
    guard verifierByteCount >= Self.minimumVerifierByteCount else {
      throw OAuthPKCEError.randomUnavailable
    }
    let bytes = try random.randomBytes(count: verifierByteCount)
    guard bytes.count == verifierByteCount, bytes.contains(where: { $0 != 0 }) else {
      throw OAuthPKCEError.randomUnavailable
    }
    self.init(verifier: OAuthEncoding.base64URL(bytes))
  }

  public init(verifier: String) {
    self.verifier = verifier
    self.challenge = OAuthEncoding.base64URL(OAuthSHA256.hash(Array(verifier.utf8)))
  }

  public static func makeState(byteCount: Int = 24, random: any OAuthRandomSource) throws -> String
  {
    guard byteCount > 0 else {
      throw OAuthPKCEError.randomUnavailable
    }
    let bytes = try random.randomBytes(count: byteCount)
    guard bytes.count == byteCount, bytes.contains(where: { $0 != 0 }) else {
      throw OAuthPKCEError.randomUnavailable
    }
    return OAuthEncoding.base64URL(bytes)
  }

  public var description: String { "OAuthPKCE(<redacted>)" }
  public var debugDescription: String { description }
}

public enum OAuthEncoding {
  /// Unpadded URL-safe base64 (RFC 4648 §5).
  public static func base64URL(_ bytes: [UInt8]) -> String {
    base64URL(Data(bytes))
  }

  /// Unpadded URL-safe base64 (RFC 4648 §5).
  public static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// `application/x-www-form-urlencoded` value: everything except RFC 3986 unreserved is escaped.
  public static func formEscape(_ value: String) -> String {
    var output = ""
    for byte in value.utf8 {
      switch byte {
      case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
        output.unicodeScalars.append(UnicodeScalar(byte))
      default:
        output += "%" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
      }
    }
    return output
  }

  /// Deterministic form body (keys sorted) so tests can compare it.
  public static func formBody(_ fields: [String: String]) -> Data {
    let text = fields.keys.sorted().map { key in
      "\(formEscape(key))=\(formEscape(fields[key] ?? ""))"
    }.joined(separator: "&")
    return Data(text.utf8)
  }

  /// Compares in time that does not depend on where the strings differ.
  public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
    let left = Array(lhs.utf8)
    let right = Array(rhs.utf8)
    guard left.count == right.count else { return false }
    var difference: UInt8 = 0
    for (a, b) in zip(left, right) {
      difference |= a ^ b
    }
    return difference == 0
  }
}

extension String {
  fileprivate func leftPadded(to length: Int) -> String {
    count >= length ? self : String(repeating: "0", count: length - count) + self
  }
}

/// FIPS 180-4 SHA-256, forwarded to the shared `NotchSHA256` module.
public enum OAuthSHA256 {
  public static func hash(_ data: Data) -> Data {
    NotchSHA256.digestData(data)
  }

  public static func hash(_ message: [UInt8]) -> [UInt8] {
    NotchSHA256.digest(message)
  }
}
