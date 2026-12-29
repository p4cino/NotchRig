import Foundation
import NotchTestSupport
import Testing

@testable import NotchCore

struct UpdateChannelTests {
  @Test func channelPropertiesMatchContract() {
    #expect(UpdateChannel.stable.displayName == "Stable")
    #expect(UpdateChannel.beta.displayName == "Beta")
    #expect(!UpdateChannel.stable.summary.isEmpty)
    #expect(!UpdateChannel.beta.summary.isEmpty)
    #expect(UpdateChannel.stable.sparkleAllowedChannels.isEmpty)
    #expect(UpdateChannel.beta.sparkleAllowedChannels == ["beta"])
    #expect(UpdateChannel.stable.appcastChannelTag == nil)
    #expect(UpdateChannel.beta.appcastChannelTag == "beta")
  }

  @Test func parsesValidTagsAndClassifiesChannels() throws {
    let stable = try #require(ReleaseTag(tag: "v1.2.3"))
    #expect(stable.rawTag == "v1.2.3")
    #expect(stable.shortVersion == "1.2.3")
    #expect(stable.major == 1)
    #expect(stable.minor == 2)
    #expect(stable.patch == 3)
    #expect(stable.prerelease == nil)
    #expect(stable.channel == .stable)
    #expect(stable.bundleVersion == "1.2.39999")
    #expect(stable.dmgFilename == "NotchHub-1.2.3-arm64.dmg")

    let unprefixed = try #require(ReleaseTag(tag: "0.0.0"))
    #expect(unprefixed.rawTag == "v0.0.0")
    #expect(unprefixed.shortVersion == "0.0.0")
    #expect(unprefixed.bundleVersion == "0.0.9999")

    let beta = try #require(ReleaseTag(tag: "v1.2.3-beta.4"))
    #expect(beta.rawTag == "v1.2.3-beta.4")
    #expect(beta.shortVersion == "1.2.3-beta.4")
    #expect(beta.prerelease == "beta.4")
    #expect(beta.channel == .beta)
    #expect(beta.bundleVersion == "1.2.34004")
    #expect(beta.dmgFilename == "NotchHub-1.2.3-beta.4-arm64.dmg")

    let rc = try #require(ReleaseTag(tag: "2.0.0-rc.1"))
    #expect(rc.channel == .beta)
    #expect(rc.bundleVersion == "2.0.7001")

    #expect(
      ReleaseTag.defaultFeedURLString
        == "https://github.com/p4cino/cmw-ai-apple/releases/download/appcast/appcast.xml")
  }

  @Test func deterministicBundleVersionOrdering() throws {
    let orderedTags = [
      "0.1.0-alpha.1",
      "0.1.0-beta.1",
      "0.1.0-beta.2",
      "0.1.0-rc.1",
      "0.1.0",
      "0.1.1-beta.1",
      "0.1.1",
    ]
    let parsed = try orderedTags.map { try #require(ReleaseTag(tag: $0)) }
    let expectedBundleVersions = [
      "0.1.1001",
      "0.1.4001",
      "0.1.4002",
      "0.1.7001",
      "0.1.9999",
      "0.1.14001",
      "0.1.19999",
    ]
    #expect(parsed.map(\.bundleVersion) == expectedBundleVersions)

    for index in 0..<(parsed.count - 1) {
      #expect(parsed[index] < parsed[index + 1])
    }
  }

  @Test func stageOffsetHandlesAliasesAndClamping() {
    #expect(ReleaseTag.stageOffset(for: nil) == 9_999)
    #expect(ReleaseTag.stageOffset(for: "a.2") == 1_002)
    #expect(ReleaseTag.stageOffset(for: "ALPHA.5") == 1_005)
    #expect(ReleaseTag.stageOffset(for: "b.3") == 4_003)
    #expect(ReleaseTag.stageOffset(for: "beta") == 4_000)
    #expect(ReleaseTag.stageOffset(for: "beta.1200") == 4_999)
    #expect(ReleaseTag.stageOffset(for: "beta.99999999999999999999999999999") == 4_999)
    #expect(ReleaseTag.stageOffset(for: "rc.foo.7") == 7_007)
    #expect(ReleaseTag.stageOffset(for: "nightly.12") == 512)
  }

  @Test(arguments: [
    "",
    "v",
    "V1.0.0",
    "1.0",
    "1.0.0.1",
    "01.0.0",
    "1.01.0",
    "1.0.01",
    "00.0.0",
    "1.0.0-",
    "1.0.0-beta.",
    "1.0.0-.beta",
    "1.0.0-beta..1",
    "1.0.0-beta-1",
    "1.0.0-beta_1",
    " 1.0.0",
    "1.0.0 ",
    "1.0.0\n",
    "1.0.0;rm -rf /",
    "1.0.0$(whoami)",
    "1.0.0\"quoted\"",
    "1.0.99999999999999999999",
  ])
  func rejectsInvalidTags(_ raw: String) {
    #expect(ReleaseTag(tag: raw) == nil)
  }

  @MainActor
  @Test func preferencesPersistOnlyOnChangeAndRecoverFromCorruptedData() throws {
    let store = InMemoryStore()
    let preferences = UpdatePreferences(store: store)
    #expect(preferences.channel == .stable)
    #expect(preferences.allowedSparkleChannels.isEmpty)

    // Setting the same default value writes nothing.
    preferences.channel = .stable
    #expect(store.storage.isEmpty)

    preferences.channel = .beta
    #expect(preferences.allowedSparkleChannels == ["beta"])
    #expect(UpdatePreferences(store: store).channel == .beta)

    // Unknown or corrupted payloads fall back to `.stable`.
    store.setData(Data(#"{"channel":"nightly"}"#.utf8), forKey: UpdatePreferences.storageKey)
    #expect(UpdatePreferences(store: store).channel == .stable)

    store.setData(Data("not json".utf8), forKey: UpdatePreferences.storageKey)
    #expect(UpdatePreferences(store: store).channel == .stable)

    // UserDefaultsStore round-trip with isolated suite.
    let suite = "UpdatePreferencesTests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let udPreferences = UpdatePreferences(defaults: defaults)
    #expect(udPreferences.channel == .stable)
    udPreferences.channel = .beta
    #expect(UpdatePreferences(defaults: defaults).channel == .beta)
  }

  @Test func updateEnvironmentSupportMatrix() {
    let validKey = Data(repeating: 0xAB, count: 32).base64EncodedString()
    let validSig = Data(repeating: 0xCD, count: 64).base64EncodedString()
    let validFeed = ReleaseTag.defaultFeedURLString

    let supported = UpdateEnvironment(
      bundlePathExtension: "app",
      bundleIdentifier: "dev.notchhub.NotchHub",
      feedURLString: validFeed,
      publicEDKey: validKey,
      isRunningTests: false
    )
    #expect(supported.isSparkleSupported)
    #expect(UpdateEnvironment.isValidEdDSAPublicKey(validKey))
    #expect(UpdateEnvironment.isValidEdDSASignature(validSig))
    #expect(!UpdateEnvironment.isValidEdDSASignature(validKey))

    // Running tests disables Sparkle.
    #expect(
      !UpdateEnvironment(
        bundlePathExtension: "app",
        bundleIdentifier: "dev.notchhub.NotchHub",
        feedURLString: validFeed,
        publicEDKey: validKey,
        isRunningTests: true
      ).isSparkleSupported)

    // Non-.app bundle disables Sparkle.
    #expect(
      !UpdateEnvironment(
        bundlePathExtension: "",
        bundleIdentifier: "dev.notchhub.NotchHub",
        feedURLString: validFeed,
        publicEDKey: validKey,
        isRunningTests: false
      ).isSparkleSupported)

    // Missing or blank bundle identifier disables Sparkle.
    #expect(
      !UpdateEnvironment(
        bundlePathExtension: "app",
        bundleIdentifier: "   ",
        feedURLString: validFeed,
        publicEDKey: validKey,
        isRunningTests: false
      ).isSparkleSupported)

    // Non-HTTPS or malformed feed URL disables Sparkle.
    #expect(
      !UpdateEnvironment(
        bundlePathExtension: "app",
        bundleIdentifier: "dev.notchhub.NotchHub",
        feedURLString: "http://example.com/appcast.xml",
        publicEDKey: validKey,
        isRunningTests: false
      ).isSparkleSupported)
    #expect(UpdateEnvironment.isValidHTTPSURL("https://example.com/appcast.xml\n") == nil)
    #expect(UpdateEnvironment.isValidHTTPSURL("https:///missing-host") == nil)

    // Missing or invalid EdDSA public key disables Sparkle.
    #expect(
      !UpdateEnvironment(
        bundlePathExtension: "app",
        bundleIdentifier: "dev.notchhub.NotchHub",
        feedURLString: validFeed,
        publicEDKey: Data(repeating: 0xAB, count: 31).base64EncodedString(),
        isRunningTests: false
      ).isSparkleSupported)
    #expect(!UpdateEnvironment.isValidEdDSAPublicKey("\(validKey)\n"))
    #expect(!UpdateEnvironment.isValidEdDSAPublicKey("not-base64!!!"))
  }
}
