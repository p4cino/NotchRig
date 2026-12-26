import Testing

@testable import NotchCore

struct HomebrewCaskManifestTests {
  private let validSHA = String(repeating: "a1b2c3d4", count: 8)
  private let placeholderSHA = String(repeating: "0", count: 64)

  @Test func rendersAndValidatesStableManifest() throws {
    let spec = HomebrewCaskSpec(version: "1.2.3", sha256: validSHA)
    let manifest = try spec.render()

    try HomebrewCaskValidator.validate(manifest)
    #expect(manifest.contains(#"cask "notch-hub" do"#))
    #expect(manifest.contains(#"arch arm: "arm64""#))
    #expect(manifest.contains(#"version "1.2.3""#))
    #expect(manifest.contains(#"sha256 "\#(validSHA)""#))
    #expect(manifest.contains("depends_on arch: :arm64"))
    #expect(manifest.contains(#"depends_on macos: ">= :tahoe""#))
    #expect(manifest.contains(#"app "NotchHub.app""#))
    #expect(manifest.contains("zap trash: ["))
  }

  @Test func placeholderChecksumHandling() throws {
    let spec = HomebrewCaskSpec(version: "1.2.3", sha256: placeholderSHA)
    #expect(throws: HomebrewCaskError.invalidChecksum(placeholderSHA)) {
      try spec.render()
    }

    let placeholderManifest = try spec.render(allowPlaceholderChecksum: true)
    #expect(throws: HomebrewCaskError.invalidChecksum(placeholderSHA)) {
      try HomebrewCaskValidator.validate(placeholderManifest)
    }
    try HomebrewCaskValidator.validate(placeholderManifest, allowPlaceholderChecksum: true)
  }

  @Test func rejectsPrereleaseAndInvalidInputsOnRender() {
    #expect(throws: HomebrewCaskError.invalidVersion("1.2.3-beta.1")) {
      try HomebrewCaskSpec(version: "1.2.3-beta.1", sha256: validSHA).render()
    }
    #expect(throws: HomebrewCaskError.invalidVersion("v1.2.3")) {
      try HomebrewCaskSpec(version: "v1.2.3", sha256: validSHA).render()
    }
    #expect(throws: HomebrewCaskError.invalidChecksum("ABCDEF")) {
      try HomebrewCaskSpec(version: "1.2.3", sha256: "ABCDEF").render()
    }
    #expect(throws: HomebrewCaskError.invalidChecksum(validSHA.uppercased())) {
      try HomebrewCaskSpec(version: "1.2.3", sha256: validSHA.uppercased()).render()
    }
    #expect(throws: HomebrewCaskError.invalidRepository("evil/repo\" ; system('id')")) {
      try HomebrewCaskSpec(
        version: "1.2.3",
        sha256: validSHA,
        repository: "evil/repo\" ; system('id')"
      ).render()
    }
  }

  @Test func validatorRejectsTamperedManifests() throws {
    let validManifest = try HomebrewCaskSpec(version: "1.2.3", sha256: validSHA).render()

    // Uppercase sha256 rejected.
    #expect(throws: (any Error).self) {
      try HomebrewCaskValidator.validate(
        validManifest.replacingOccurrences(of: validSHA, with: validSHA.uppercased()))
    }

    // Prerelease version rejected.
    #expect(throws: (any Error).self) {
      try HomebrewCaskValidator.validate(
        validManifest.replacingOccurrences(
          of: #"version "1.2.3""#, with: #"version "1.2.3-beta.1""#)
      )
    }

    // Missing required directives rejected.
    for directive in [
      "depends_on arch: :arm64",
      #"depends_on macos: ">= :tahoe""#,
      #"app "NotchHub.app""#,
      "zap trash: [",
    ] {
      #expect(throws: (any Error).self) {
        try HomebrewCaskValidator.validate(
          validManifest.replacingOccurrences(of: directive, with: ""))
      }
    }

    // Ruby interpolation / injection payloads rejected.
    let interpolated = validManifest.replacingOccurrences(
      of: #"name "Notch Hub""#,
      with: #"name "Notch #{system('id')}""#
    )
    #expect(throws: (any Error).self) {
      try HomebrewCaskValidator.validate(interpolated)
    }

    let backtickPayload = validManifest + "\n`id`\n"
    #expect(throws: (any Error).self) {
      try HomebrewCaskValidator.validate(backtickPayload)
    }
  }
}
