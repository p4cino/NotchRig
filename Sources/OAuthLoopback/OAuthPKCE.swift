import Foundation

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

/// FIPS 180-4 SHA-256, identical on macOS and Linux with zero CryptoKit or Security dependency.
public enum OAuthSHA256 {
  private static let roundConstants: [UInt32] = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4,
    0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe,
    0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f,
    0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da, 0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
    0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc,
    0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
    0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070, 0x19a4_c116,
    0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
    0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7,
    0xc671_78f2,
  ]

  public static func hash(_ data: Data) -> Data {
    Data(hash(Array(data)))
  }

  public static func hash(_ message: [UInt8]) -> [UInt8] {
    var state: [UInt32] = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab,
      0x5be0_cd19,
    ]

    var padded = message
    padded.append(0x80)
    while padded.count % 64 != 56 {
      padded.append(0)
    }
    let bitLength = UInt64(message.count) &* 8
    for shift in stride(from: 56, through: 0, by: -8) {
      padded.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
    }

    var schedule = [UInt32](repeating: 0, count: 64)
    for blockStart in stride(from: 0, to: padded.count, by: 64) {
      for index in 0..<16 {
        let offset = blockStart + index * 4
        schedule[index] =
          UInt32(padded[offset]) << 24 | UInt32(padded[offset + 1]) << 16
          | UInt32(padded[offset + 2]) << 8 | UInt32(padded[offset + 3])
      }
      for index in 16..<64 {
        let s0 =
          rotateRight(schedule[index - 15], 7) ^ rotateRight(schedule[index - 15], 18)
          ^ (schedule[index - 15] >> 3)
        let s1 =
          rotateRight(schedule[index - 2], 17) ^ rotateRight(schedule[index - 2], 19)
          ^ (schedule[index - 2] >> 10)
        schedule[index] = schedule[index - 16] &+ s0 &+ schedule[index - 7] &+ s1
      }

      var a = state[0]
      var b = state[1]
      var c = state[2]
      var d = state[3]
      var e = state[4]
      var f = state[5]
      var g = state[6]
      var h = state[7]
      for index in 0..<64 {
        let s1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
        let choice = (e & f) ^ (~e & g)
        let temp1 = h &+ s1 &+ choice &+ roundConstants[index] &+ schedule[index]
        let s0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
        let majority = (a & b) ^ (a & c) ^ (b & c)
        let temp2 = s0 &+ majority
        h = g
        g = f
        f = e
        e = d &+ temp1
        d = c
        c = b
        b = a
        a = temp1 &+ temp2
      }
      state[0] = state[0] &+ a
      state[1] = state[1] &+ b
      state[2] = state[2] &+ c
      state[3] = state[3] &+ d
      state[4] = state[4] &+ e
      state[5] = state[5] &+ f
      state[6] = state[6] &+ g
      state[7] = state[7] &+ h
    }

    return state.flatMap { word in
      [
        UInt8(word >> 24), UInt8((word >> 16) & 0xFF), UInt8((word >> 8) & 0xFF),
        UInt8(word & 0xFF),
      ]
    }
  }

  private static func rotateRight(_ value: UInt32, _ count: UInt32) -> UInt32 {
    (value >> count) | (value << (32 - count))
  }
}
