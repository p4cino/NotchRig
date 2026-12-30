import Foundation

/// Errors thrown when rendering or validating a Homebrew Cask manifest.
public enum HomebrewCaskError: Error, Equatable, Sendable {
  case invalidVersion(String)
  case invalidChecksum(String)
  case invalidRepository(String)
  case invalidToken(String)
  case invalidAppName(String)
  case invalidMinimumMacOS(String)
  case unsafeManifestContent(String)
  case missingRequiredDirective(String)
}

/// Specification used to generate a Homebrew Cask Ruby manifest for NotchRig.
public struct HomebrewCaskSpec: Equatable, Sendable {
  public let version: String
  public let sha256: String
  public let repository: String
  public let token: String
  public let appName: String
  public let minimumMacOS: String

  public init(
    version: String,
    sha256: String,
    repository: String = "p4cino/NotchRig",
    token: String = "notchrig",
    appName: String = "NotchRig.app",
    minimumMacOS: String = "tahoe"
  ) {
    self.version = version
    self.sha256 = sha256
    self.repository = repository
    self.token = token
    self.appName = appName
    self.minimumMacOS = minimumMacOS
  }

  /// Renders the Homebrew Cask Ruby manifest after validating all fields.
  public func render(allowPlaceholderChecksum: Bool = false) throws -> String {
    guard Self.isValidStableVersion(version) else {
      throw HomebrewCaskError.invalidVersion(version)
    }
    guard Self.isValidChecksum(sha256, allowPlaceholderChecksum: allowPlaceholderChecksum) else {
      throw HomebrewCaskError.invalidChecksum(sha256)
    }
    guard Self.isValidRepository(repository) else {
      throw HomebrewCaskError.invalidRepository(repository)
    }
    guard Self.isValidToken(token) else {
      throw HomebrewCaskError.invalidToken(token)
    }
    guard Self.isValidAppName(appName) else {
      throw HomebrewCaskError.invalidAppName(appName)
    }
    guard Self.isValidMinimumMacOS(minimumMacOS) else {
      throw HomebrewCaskError.invalidMinimumMacOS(minimumMacOS)
    }

    let dmgTemplate = "NotchRig-#{version}-#{arch}.dmg"
    let releaseURL = "https://github.com/\(repository)/releases/download/v#{version}/\(dmgTemplate)"

    return """
      cask "\(token)" do
        arch arm: "arm64"

        version "\(version)"
        # Updated automatically by Scripts/update_cask.py during stable releases.
        sha256 "\(sha256)"

        url "\(releaseURL)"
        name "NotchRig"
        desc "Open-source macOS notch utility rig with Live Activities and plugins"
        homepage "https://github.com/\(repository)"

        livecheck do
          url :url
          strategy :github_latest
        end

        auto_updates true
        depends_on arch: :arm64
        depends_on macos: ">= :\(minimumMacOS)"

        app "\(appName)"

        zap trash: [
          "~/Library/Application Support/NotchRig",
          "~/Library/Application Support/dev.notchrig.NotchRig",
          "~/Library/Caches/NotchRig",
          "~/Library/Caches/dev.notchrig.NotchRig",
          "~/Library/HTTPStorages/dev.notchrig.NotchRig",
          "~/Library/Preferences/dev.notchrig.NotchRig.plist",
          "~/Library/Saved Application State/dev.notchrig.NotchRig.savedState",
        ]
      end
      """ + "\n"
  }

  static func isValidStableVersion(_ version: String) -> Bool {
    guard !version.isEmpty,
      let tag = ReleaseTag(tag: version),
      tag.channel == .stable,
      version == tag.shortVersion
    else {
      return false
    }
    return true
  }

  static func isValidChecksum(_ sha256: String, allowPlaceholderChecksum: Bool) -> Bool {
    guard sha256.count == 64,
      sha256.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") })
    else {
      return false
    }
    if !allowPlaceholderChecksum && sha256 == String(repeating: "0", count: 64) {
      return false
    }
    return true
  }

  static func isValidRepository(_ repository: String) -> Bool {
    let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }
    return parts.allSatisfy { segment in
      !segment.isEmpty
        && segment != "."
        && segment != ".."
        && !segment.contains("..")
        && segment.allSatisfy {
          ($0 >= "A" && $0 <= "Z")
            || ($0 >= "a" && $0 <= "z")
            || ($0 >= "0" && $0 <= "9")
            || $0 == "_"
            || $0 == "."
            || $0 == "-"
        }
    }
  }

  static func isValidToken(_ token: String) -> Bool {
    !token.isEmpty
      && token.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" }
  }

  static func isValidAppName(_ appName: String) -> Bool {
    guard appName.hasSuffix(".app"), appName.count > 4 else { return false }
    return appName.allSatisfy {
      ($0 >= "A" && $0 <= "Z")
        || ($0 >= "a" && $0 <= "z")
        || ($0 >= "0" && $0 <= "9")
        || $0 == "."
        || $0 == "_"
        || $0 == "-"
        || $0 == " "
    }
  }

  static func isValidMinimumMacOS(_ minimumMacOS: String) -> Bool {
    !minimumMacOS.isEmpty
      && minimumMacOS.allSatisfy {
        ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "_"
      }
  }
}

/// Validates a rendered Homebrew Cask Ruby manifest against formatting and safety invariants.
public enum HomebrewCaskValidator {
  public static func validate(
    _ content: String,
    allowPlaceholderChecksum: Bool = false
  ) throws {
    let lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let forbiddenSubstrings = ["`", "$(", "system(", "exec(", "eval(", "Kernel.", "%x"]
    for token in forbiddenSubstrings where content.contains(token) {
      throw HomebrewCaskError.unsafeManifestContent("Forbidden Ruby construct '\(token)'")
    }

    let trimmedLines = lines.map { $0.trimmingCharacters(in: .whitespaces) }
    guard trimmedLines.contains(#"cask "notchrig" do"#) else {
      throw HomebrewCaskError.missingRequiredDirective(#"cask "notchrig""#)
    }

    let versionValue = try singleQuotedValue(named: "version", in: trimmedLines)
    guard HomebrewCaskSpec.isValidStableVersion(versionValue) else {
      throw HomebrewCaskError.invalidVersion(versionValue)
    }

    let checksumValue = try singleQuotedValue(named: "sha256", in: trimmedLines)
    guard
      HomebrewCaskSpec.isValidChecksum(
        checksumValue, allowPlaceholderChecksum: allowPlaceholderChecksum)
    else {
      throw HomebrewCaskError.invalidChecksum(checksumValue)
    }

    let urlValue = try singleQuotedValue(named: "url", in: trimmedLines)
    try validateReleaseURL(urlValue)

    for (index, line) in trimmedLines.enumerated() {
      let stripped = line.replacingOccurrences(of: "#{version}", with: "")
        .replacingOccurrences(of: "#{arch}", with: "")
      if stripped.contains("#{") {
        throw HomebrewCaskError.unsafeManifestContent(
          "Unexpected Ruby interpolation on line \(index + 1)")
      }
    }

    guard trimmedLines.contains("depends_on arch: :arm64") else {
      throw HomebrewCaskError.missingRequiredDirective("depends_on arch: :arm64")
    }
    guard trimmedLines.contains(#"depends_on macos: ">= :tahoe""#) else {
      throw HomebrewCaskError.missingRequiredDirective(#"depends_on macos: ">= :tahoe""#)
    }
    guard trimmedLines.contains(#"app "NotchRig.app""#) else {
      throw HomebrewCaskError.missingRequiredDirective(#"app "NotchRig.app""#)
    }
    guard trimmedLines.contains("zap trash: [") else {
      throw HomebrewCaskError.missingRequiredDirective("zap trash:")
    }
  }

  private static func singleQuotedValue(named key: String, in lines: [String]) throws -> String {
    let prefix = "\(key) \""
    let matches = lines.filter { $0.hasPrefix(prefix) }
    guard matches.count == 1, let line = matches.first, line.hasSuffix("\"") else {
      throw HomebrewCaskError.missingRequiredDirective(key)
    }
    let start = line.index(line.startIndex, offsetBy: prefix.count)
    let end = line.index(before: line.endIndex)
    let value = String(line[start..<end])
    if value.contains("\"") || value.contains("\\") {
      throw HomebrewCaskError.unsafeManifestContent("Invalid characters in \(key)")
    }
    return value
  }

  private static func validateReleaseURL(_ url: String) throws {
    let prefix = "https://github.com/"
    let suffix = "/releases/download/v#{version}/NotchRig-#{version}-#{arch}.dmg"
    guard url.hasPrefix(prefix), url.hasSuffix(suffix) else {
      throw HomebrewCaskError.unsafeManifestContent("Invalid release URL template")
    }
    let start = url.index(url.startIndex, offsetBy: prefix.count)
    let end = url.index(url.endIndex, offsetBy: -suffix.count)
    let repository = String(url[start..<end])
    guard HomebrewCaskSpec.isValidRepository(repository) else {
      throw HomebrewCaskError.invalidRepository(repository)
    }
  }
}
