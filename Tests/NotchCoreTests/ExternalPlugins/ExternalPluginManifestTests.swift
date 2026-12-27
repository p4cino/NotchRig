import Foundation
import NotchCore
import NotchPluginSDK
import Testing

@Suite("ExternalPluginManifest")
struct ExternalPluginManifestTests {
  private let hostSDK = NotchPluginSDKVersion(major: 1, minor: 2, patch: 0)

  private func makeJSON(overrides: [String: Any] = [:]) throws -> Data {
    var dict: [String: Any] = [
      "id": "com.example.hello",
      "name": "Hello Plugin",
      "shortName": "Hello",
      "summary": "Says hello from an isolated process.",
      "category": "productivity",
      "systemImage": "sparkles",
      "version": "1.0.0",
      "sdkVersion": "1.0.0",
      "executable": "Contents/MacOS/hello",
      "permissions": ["notifications"],
    ]
    for (key, value) in overrides {
      dict[key] = value
    }
    return try JSONSerialization.data(withJSONObject: dict)
  }

  @Test("Decodes and validates valid manifest and forces isEnabledByDefault = false")
  func validManifest() throws {
    let data = try makeJSON()
    let manifest = try ExternalPluginManifest.decodeAndValidate(
      from: data, currentSDKVersion: hostSDK)

    #expect(manifest.id == PluginID("com.example.hello"))
    #expect(manifest.name == "Hello Plugin")
    #expect(manifest.shortName == "Hello")
    #expect(manifest.category == .productivity)
    #expect(manifest.permissions == [.notifications])
    #expect(manifest.executable == "Contents/MacOS/hello")

    let sdkManifest = manifest.toPluginManifest()
    #expect(sdkManifest.isEnabledByDefault == false)
    #expect(sdkManifest.shortName == "Hello")
  }

  @Test(
    "Rejects invalid plugin identifiers",
    arguments: [
      "ab", "single", ".leading.dot", "trailing.dot.", "com..double", "com.bad/id", "com.bad id",
      "com.-dash",
    ]
  )
  func rejectsInvalidIDs(_ id: String) throws {
    let data = try makeJSON(overrides: ["id": id])
    #expect(throws: ExternalPluginValidationError.invalidID(id)) {
      _ = try ExternalPluginManifest.decodeAndValidate(from: data, currentSDKVersion: hostSDK)
    }
  }

  @Test(
    "Rejects unsafe executable paths",
    arguments: [
      "",
      "/usr/bin/python3",
      "../escape",
      "bin/../escape",
      "bin/./run",
      "bin\\run",
      "bin/run/",
      "bin//run",
      "bin/run\u{0000}x",
    ]
  )
  func rejectsUnsafeExecutablePaths(_ path: String) throws {
    let data = try makeJSON(overrides: ["executable": path])
    #expect(throws: ExternalPluginValidationError.invalidExecutablePath(path)) {
      _ = try ExternalPluginManifest.decodeAndValidate(from: data, currentSDKVersion: hostSDK)
    }
  }

  @Test("Rejects incompatible SDK major and newer minor versions")
  func rejectsIncompatibleSDK() throws {
    let majorMismatch = try makeJSON(overrides: ["sdkVersion": "2.0.0"])
    #expect(
      throws: ExternalPluginValidationError.incompatibleSDK(
        required: NotchPluginSDKVersion(major: 2, minor: 0, patch: 0),
        current: hostSDK
      )
    ) {
      _ = try ExternalPluginManifest.decodeAndValidate(
        from: majorMismatch, currentSDKVersion: hostSDK)
    }

    let newerMinor = try makeJSON(overrides: ["sdkVersion": "1.3.0"])
    #expect(
      throws: ExternalPluginValidationError.incompatibleSDK(
        required: NotchPluginSDKVersion(major: 1, minor: 3, patch: 0),
        current: hostSDK
      )
    ) {
      _ = try ExternalPluginManifest.decodeAndValidate(
        from: newerMinor, currentSDKVersion: hostSDK)
    }
  }

  @Test("Rejects unknown category and permission values")
  func rejectsBadCategoryAndPermissions() throws {
    let badCategory = try makeJSON(overrides: ["category": "games"])
    #expect(throws: ExternalPluginValidationError.invalidCategory("games")) {
      _ = try ExternalPluginManifest.decodeAndValidate(
        from: badCategory, currentSDKVersion: hostSDK)
    }

    let badPermission = try makeJSON(overrides: ["permissions": ["fullDiskAccess"]])
    #expect(throws: ExternalPluginValidationError.invalidPermission("fullDiskAccess")) {
      _ = try ExternalPluginManifest.decodeAndValidate(
        from: badPermission, currentSDKVersion: hostSDK)
    }
  }

  @Test("Strips control, bidi, format, and separator characters and enforces length limits")
  func stripsControlCharsAndCapsLengths() throws {
    let dirtyName =
      "  Hello\u{0007}\u{001B}\u{202E}\u{2066}\u{200B}\u{FEFF}\u{2028}\u{2029} Plugin  "
    let sanitized = try ExternalPluginManifest.decodeAndValidate(
      from: try makeJSON(overrides: ["name": dirtyName]),
      currentSDKVersion: hostSDK
    )
    #expect(sanitized.name == "Hello Plugin")

    // Executable path must reject bidi/format characters.
    let bidiExec = "bin/\u{202E}run"
    #expect(throws: ExternalPluginValidationError.invalidExecutablePath(bidiExec)) {
      _ = try ExternalPluginManifest.decodeAndValidate(
        from: try makeJSON(overrides: ["executable": bidiExec]),
        currentSDKVersion: hostSDK
      )
    }

    let tooLongName = String(repeating: "A", count: ExternalPluginManifest.maxNameLength + 1)
    let badName = try makeJSON(overrides: ["name": tooLongName])
    do {
      _ = try ExternalPluginManifest.decodeAndValidate(from: badName, currentSDKVersion: hostSDK)
      Issue.record("Expected oversized name to fail validation")
    } catch .invalidDisplayText(let field, _) {
      #expect(field == "name")
    }

    let oversized = Data(repeating: 0x20, count: ExternalPluginManifest.maxManifestBytes + 1)
    #expect(
      throws: ExternalPluginValidationError.manifestTooLarge(
        ExternalPluginManifest.maxManifestBytes + 1)
    ) {
      _ = try ExternalPluginManifest.decodeAndValidate(from: oversized, currentSDKVersion: hostSDK)
    }
  }
}
