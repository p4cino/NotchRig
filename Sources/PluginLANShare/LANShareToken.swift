import Foundation

#if canImport(Security)
  import Security
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

public enum LANShareTokenError: Error, Equatable, Sendable {
  case entropyUnavailable
  case invalidLength
}

/// Cryptographically secure session token generator and constant-time comparator.
public enum LANShareToken {
  /// Default entropy: 32 bytes (256 bits) -> 43 unpadded base64url characters.
  public static let defaultByteCount = 32
  /// Minimum accepted entropy: 16 bytes (128 bits) -> 22 unpadded base64url characters.
  public static let minimumByteCount = 16
  public static let minimumEncodedLength = 22

  /// Generates an unpadded base64url token backed by the OS CSPRNG.
  ///
  /// Throws if CSPRNG entropy cannot be obtained; never falls back to a weaker RNG.
  public static func generate(byteCount: Int = defaultByteCount) throws -> String {
    guard byteCount >= minimumByteCount else {
      throw LANShareTokenError.invalidLength
    }
    var bytes = [UInt8](repeating: 0, count: byteCount)
    try fillRandomBytes(&bytes)
    return base64URLEncode(bytes)
  }

  /// Constant-time comparison over UTF-8 byte sequences.
  ///
  /// Iterates over the full expected token length without returning early on byte mismatch, and
  /// tracks length inequality without integer truncation.
  public static func constantTimeEquals(expected: String, candidate: String) -> Bool {
    let expectedBytes = Array(expected.utf8)
    let candidateBytes = Array(candidate.utf8)
    guard !expectedBytes.isEmpty else { return false }

    var diff: Int = expectedBytes.count == candidateBytes.count ? 0 : 1
    for index in 0..<expectedBytes.count {
      let candidateByte: UInt8 = index < candidateBytes.count ? candidateBytes[index] : 0
      diff |= Int(expectedBytes[index] ^ candidateByte)
    }
    return diff == 0
  }

  /// Returns `true` when `token` uses only unpadded base64url ASCII characters and meets the
  /// minimum length requirement.
  public static func isValidFormat(_ token: String) -> Bool {
    let utf8 = token.utf8
    guard utf8.count >= minimumEncodedLength else { return false }
    for byte in utf8 where !isBase64URLByte(byte) {
      return false
    }
    return true
  }

  public static func base64URLEncode(_ bytes: [UInt8]) -> String {
    Data(bytes)
      .base64EncodedString()
      .replacing("+", with: "-")
      .replacing("/", with: "_")
      .replacing("=", with: "")
  }

  private static func isBase64URLByte(_ byte: UInt8) -> Bool {
    (byte >= 0x41 && byte <= 0x5A)  // A-Z
      || (byte >= 0x61 && byte <= 0x7A)  // a-z
      || (byte >= 0x30 && byte <= 0x39)  // 0-9
      || byte == 0x2D  // -
      || byte == 0x5F  // _
  }

  private static func fillRandomBytes(_ bytes: inout [UInt8]) throws {
    #if canImport(Security)
      let status = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
        guard let baseAddress = buffer.baseAddress else { return errSecParam }
        return SecRandomCopyBytes(kSecRandomDefault, buffer.count, baseAddress)
      }
      guard status == errSecSuccess else {
        throw LANShareTokenError.entropyUnavailable
      }
    #else
      let fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC)
      guard fd >= 0 else {
        throw LANShareTokenError.entropyUnavailable
      }
      defer { close(fd) }

      var offset = 0
      try bytes.withUnsafeMutableBytes { buffer in
        guard let baseAddress = buffer.baseAddress else {
          throw LANShareTokenError.entropyUnavailable
        }
        while offset < buffer.count {
          let readCount = read(fd, baseAddress.advanced(by: offset), buffer.count - offset)
          if readCount < 0 {
            if errno == EINTR { continue }
            throw LANShareTokenError.entropyUnavailable
          }
          if readCount == 0 {
            throw LANShareTokenError.entropyUnavailable
          }
          offset += readCount
        }
      }
    #endif
  }
}
