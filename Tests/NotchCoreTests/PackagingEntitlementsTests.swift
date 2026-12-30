import Foundation
import Testing

/// Hardened Runtime entitlements must stay intact and `build-app.sh` must sign the app bundle
/// once with `--entitlements` instead of signing the inner executable separately.
@Suite("Packaging entitlements and signing")
struct PackagingEntitlementsTests {
  private static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  private static let requiredEntitlements = [
    "com.apple.security.automation.apple-events",
    "com.apple.security.device.audio-input",
    "com.apple.security.device.bluetooth",
    "com.apple.security.device.camera",
    "com.apple.security.personal-information.calendars",
    "com.apple.security.personal-information.location",
  ]

  @Test func entitlementsPlistEnablesAllRequiredHardenedRuntimeKeys() throws {
    let url = Self.repositoryRoot.appending(path: "Packaging/NotchRig.entitlements")
    let data = try Data(contentsOf: url)
    let plist = try #require(
      PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    )

    for key in Self.requiredEntitlements {
      #expect(plist[key] as? Bool == true, "Expected entitlement \(key) to be true")
    }
  }

  @Test func buildScriptSignsBundleOnceWithEntitlementsAndVerifiesCalendars() throws {
    let url = Self.repositoryRoot.appending(path: "Scripts/build-app.sh")
    let script = try String(contentsOf: url, encoding: .utf8)
    let codeLines =
      script
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.hasPrefix("#") }

    let directBinarySigns = codeLines.filter {
      $0.hasPrefix("codesign ") && $0.contains("\"$APP_BIN\"")
    }
    #expect(
      directBinarySigns.isEmpty, "Unexpected direct codesign on $APP_BIN: \(directBinarySigns)")

    let bundleSignLines = codeLines.filter {
      $0.hasPrefix("codesign ") && $0.contains("--sign ") && $0.contains("\"$STAGE_APP\"")
    }
    #expect(!bundleSignLines.isEmpty)
    for line in bundleSignLines {
      #expect(
        line.contains("--entitlements \"$ENTITLEMENTS\""),
        "Bundle codesign must include --entitlements \"$ENTITLEMENTS\": \(line)"
      )
    }

    #expect(script.contains("codesign -d --entitlements - \"$STAGE_APP\""))
    #expect(script.contains("com.apple.security.personal-information.calendars"))
  }
}
