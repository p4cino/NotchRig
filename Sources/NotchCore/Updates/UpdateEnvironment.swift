import Foundation

/// Runtime environment checks determining whether Sparkle auto-updates can safely start.
public struct UpdateEnvironment: Equatable, Sendable {
  public let bundlePathExtension: String
  public let bundleIdentifier: String?
  public let feedURLString: String?
  public let publicEDKey: String?
  public let isRunningTests: Bool

  public init(
    bundlePathExtension: String,
    bundleIdentifier: String?,
    feedURLString: String?,
    publicEDKey: String?,
    isRunningTests: Bool
  ) {
    self.bundlePathExtension = bundlePathExtension
    self.bundleIdentifier = bundleIdentifier
    self.feedURLString = feedURLString
    self.publicEDKey = publicEDKey
    self.isRunningTests = isRunningTests
  }

  /// True only inside a packaged `.app` bundle with a valid HTTPS feed URL and 32-byte EdDSA key.
  public var isSparkleSupported: Bool {
    guard !isRunningTests else { return false }
    guard bundlePathExtension.lowercased() == "app" else { return false }
    guard let bundleIdentifier,
      !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return false
    }
    guard Self.isValidHTTPSURL(feedURLString) != nil else { return false }
    return Self.isValidEdDSAPublicKey(publicEDKey)
  }

  public static func isValidEdDSAPublicKey(_ value: String?) -> Bool {
    decodeStrictBase64(value, expectedByteCount: 32) != nil
  }

  public static func isValidEdDSASignature(_ value: String?) -> Bool {
    decodeStrictBase64(value, expectedByteCount: 64) != nil
  }

  public static func isValidHTTPSURL(_ value: String?) -> URL? {
    guard let value, !value.isEmpty else { return nil }
    let hasControlOrWhitespace = value.unicodeScalars.contains { scalar in
      CharacterSet.whitespacesAndNewlines.contains(scalar)
        || CharacterSet.controlCharacters.contains(scalar)
    }
    guard !hasControlOrWhitespace else { return nil }
    guard let url = URL(string: value),
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      let host = components.host,
      !host.isEmpty
    else {
      return nil
    }
    return url
  }

  public static func current(
    bundle: Bundle = .main,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> UpdateEnvironment {
    let runningXCTest: Bool
    #if canImport(ObjectiveC)
      runningXCTest = NSClassFromString("XCTestCase") != nil
    #else
      runningXCTest = false
    #endif
    let isRunningTests =
      environment["XCTestConfigurationFilePath"] != nil
      || environment["SWIFT_TESTING"] != nil
      || runningXCTest

    return UpdateEnvironment(
      bundlePathExtension: bundle.bundleURL.pathExtension,
      bundleIdentifier: bundle.bundleIdentifier,
      feedURLString: bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
      publicEDKey: bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
      isRunningTests: isRunningTests
    )
  }

  private static func decodeStrictBase64(_ value: String?, expectedByteCount: Int) -> Data? {
    guard let value, !value.isEmpty else { return nil }
    let isBase64Charset = value.unicodeScalars.allSatisfy { scalar in
      (scalar >= "A" && scalar <= "Z")
        || (scalar >= "a" && scalar <= "z")
        || (scalar >= "0" && scalar <= "9")
        || scalar == "+"
        || scalar == "/"
        || scalar == "="
    }
    guard isBase64Charset else { return nil }
    guard let decoded = Data(base64Encoded: value) else { return nil }
    guard decoded.count == expectedByteCount, decoded.base64EncodedString() == value else {
      return nil
    }
    return decoded
  }
}
