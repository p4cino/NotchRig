import Foundation
import Testing

@testable import PluginLANShare

@Suite("LANShareToken")
struct LANShareTokenTests {
  @Test("Generated token has 256-bit entropy length, unpadded base64url charset, and uniqueness")
  func generatedTokenProperties() throws {
    var seen = Set<String>()
    for _ in 0..<100 {
      let token = try LANShareToken.generate()
      #expect(token.count == 43)
      #expect(token.count >= LANShareToken.minimumEncodedLength)
      #expect(!token.contains("="))
      #expect(!token.contains("+"))
      #expect(!token.contains("/"))
      #expect(LANShareToken.isValidFormat(token))
      #expect(seen.insert(token).inserted)
    }
  }

  @Test("Rejects requested entropy below 128 bits")
  func rejectsShortEntropy() {
    #expect(throws: LANShareTokenError.invalidLength) {
      _ = try LANShareToken.generate(byteCount: 15)
    }
  }

  @Test("Constant-time equality handles equal, single-byte diffs, empty, UTF-8, and +256 len diff")
  func constantTimeEqualsEdgeCases() {
    let expected = String(repeating: "a", count: 43)
    #expect(LANShareToken.constantTimeEquals(expected: expected, candidate: expected))

    // Single-character differences at first, middle, and last positions.
    let diffFirst = "b" + String(expected.dropFirst())
    let diffMiddle =
      String(expected.prefix(21)) + "b" + String(expected.dropFirst(22))
    let diffLast = String(expected.dropLast()) + "b"
    #expect(!LANShareToken.constantTimeEquals(expected: expected, candidate: diffFirst))
    #expect(!LANShareToken.constantTimeEquals(expected: expected, candidate: diffMiddle))
    #expect(!LANShareToken.constantTimeEquals(expected: expected, candidate: diffLast))

    // Empty strings always return false.
    #expect(!LANShareToken.constantTimeEquals(expected: "", candidate: ""))
    #expect(!LANShareToken.constantTimeEquals(expected: expected, candidate: ""))
    #expect(!LANShareToken.constantTimeEquals(expected: "", candidate: expected))

    // Length difference of exactly 256 bytes MUST NOT collide via UInt8 truncation.
    let longerBy256 = expected + String(repeating: "x", count: 256)
    #expect(!LANShareToken.constantTimeEquals(expected: expected, candidate: longerBy256))
    #expect(!LANShareToken.constantTimeEquals(expected: longerBy256, candidate: expected))

    // Shorter prefix must fail.
    #expect(
      !LANShareToken.constantTimeEquals(expected: expected, candidate: String(expected.prefix(42)))
    )

    // Multi-byte UTF-8 input.
    #expect(!LANShareToken.constantTimeEquals(expected: expected, candidate: "zażółć"))
    #expect(LANShareToken.constantTimeEquals(expected: "zażółć", candidate: "zażółć"))
  }

  @Test("Token format validator rejects traversal, padding, percent-encoding, and short tokens")
  func formatValidator() {
    #expect(!LANShareToken.isValidFormat("short"))
    #expect(!LANShareToken.isValidFormat(String(repeating: "a", count: 21)))
    #expect(LANShareToken.isValidFormat(String(repeating: "a", count: 22)))
    #expect(!LANShareToken.isValidFormat(String(repeating: "a", count: 22) + "="))
    #expect(!LANShareToken.isValidFormat(String(repeating: "a", count: 20) + ".."))
    #expect(!LANShareToken.isValidFormat(String(repeating: "a", count: 20) + "%2"))
    #expect(!LANShareToken.isValidFormat(String(repeating: "a", count: 20) + "/a"))
    #expect(!LANShareToken.isValidFormat(String(repeating: "a", count: 20) + "\0a"))
  }
}
