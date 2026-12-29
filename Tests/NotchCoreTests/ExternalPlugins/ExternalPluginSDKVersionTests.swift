import Foundation
import NotchPluginSDK
import Testing

@Suite("NotchPluginSDKVersion")
struct ExternalPluginSDKVersionTests {
  @Test("Current SDK version is 1.2.0")
  func currentVersion() {
    #expect(NotchPluginSDKVersion.current == NotchPluginSDKVersion(major: 1, minor: 2, patch: 0))
    #expect(NotchPluginSDKVersion.current.description == "1.2.0")
  }

  @Test(
    "Parses valid semantic version strings",
    arguments: [
      ("0.0.0", NotchPluginSDKVersion(major: 0, minor: 0, patch: 0)),
      ("0.2.1", NotchPluginSDKVersion(major: 0, minor: 2, patch: 1)),
      ("1.0.0", NotchPluginSDKVersion(major: 1, minor: 0, patch: 0)),
      ("12.34.56", NotchPluginSDKVersion(major: 12, minor: 34, patch: 56)),
    ]
  )
  func parseValid(_ raw: String, expected: NotchPluginSDKVersion) {
    #expect(NotchPluginSDKVersion.parse(raw) == expected)
  }

  @Test(
    "Rejects malformed semantic version strings",
    arguments: [
      "",
      "1",
      "1.0",
      "1.0.0.0",
      "v1.0.0",
      " 1.0.0",
      "1.0.0 ",
      "01.0.0",
      "1.02.0",
      "1.0.03",
      "1.0.0-alpha",
      "1.0.0+build.1",
      "-1.0.0",
      "1.-2.0",
      "a.b.c",
      "1..0",
    ]
  )
  func parseInvalid(_ raw: String) {
    #expect(NotchPluginSDKVersion.parse(raw) == nil)
  }

  @Test("Semantic version compatibility matrix")
  func compatibilityMatrix() {
    let v010 = NotchPluginSDKVersion(major: 0, minor: 1, patch: 0)
    let v020 = NotchPluginSDKVersion(major: 0, minor: 2, patch: 0)
    let v023 = NotchPluginSDKVersion(major: 0, minor: 2, patch: 3)
    let v100 = NotchPluginSDKVersion(major: 1, minor: 0, patch: 0)
    let v110 = NotchPluginSDKVersion(major: 1, minor: 1, patch: 0)
    let v120 = NotchPluginSDKVersion(major: 1, minor: 2, patch: 0)
    let v130 = NotchPluginSDKVersion(major: 1, minor: 3, patch: 0)
    let v200 = NotchPluginSDKVersion(major: 2, minor: 0, patch: 0)

    #expect(v100.isCompatible(with: v100))
    #expect(v110.isCompatible(with: v100))
    #expect(v110.isCompatible(with: v110))
    #expect(v120.isCompatible(with: v100))
    #expect(v120.isCompatible(with: v110))
    #expect(v120.isCompatible(with: v120))
    #expect(!v120.isCompatible(with: v130))
    #expect(!v120.isCompatible(with: v200))
    #expect(!v110.isCompatible(with: v120))
    #expect(!v110.isCompatible(with: v200))
    #expect(!v100.isCompatible(with: v200))
    #expect(!v200.isCompatible(with: v100))

    // Pre-1.0 requires exact minor match.
    #expect(v023.isCompatible(with: v020))
    #expect(!v020.isCompatible(with: v010))
    #expect(!v010.isCompatible(with: v020))

    // Negative components are never compatible.
    let negative = NotchPluginSDKVersion(major: -1, minor: 0, patch: 0)
    #expect(!negative.isCompatible(with: negative))
    #expect(!v100.isCompatible(with: negative))
  }

  @Test("Comparable and Codable round-trip")
  func comparableAndCodable() throws {
    let v1 = NotchPluginSDKVersion(major: 1, minor: 0, patch: 9)
    let v2 = NotchPluginSDKVersion(major: 1, minor: 1, patch: 0)
    let v3 = NotchPluginSDKVersion(major: 2, minor: 0, patch: 0)
    #expect(v1 < v2)
    #expect(v2 < v3)

    let encoded = try JSONEncoder().encode(v1)
    let decoded = try JSONDecoder().decode(NotchPluginSDKVersion.self, from: encoded)
    #expect(decoded == v1)
  }
}
