import Foundation

/// Release channel controlling which builds the updater offers.
public enum UpdateChannel: String, CaseIterable, Codable, Hashable, Sendable {
  case stable
  case beta

  /// Human-readable label shown in Settings.
  public var displayName: String {
    switch self {
    case .stable: NotchStrings.string("Stable")
    case .beta: NotchStrings.string("Beta")
    }
  }

  /// Short explanation shown beneath the channel picker in Settings.
  public var summary: String {
    switch self {
    case .stable: NotchStrings.string("Recommended releases tested for everyday use.")
    case .beta: NotchStrings.string("Early builds with upcoming features and fixes.")
    }
  }

  /// Channel identifiers passed to Sparkle's `allowedChannels(for:)`.
  public var sparkleAllowedChannels: Set<String> {
    switch self {
    case .stable: []
    case .beta: ["beta"]
    }
  }

  /// Optional `<sparkle:channel>` value emitted in appcast items.
  public var appcastChannelTag: String? {
    switch self {
    case .stable: nil
    case .beta: "beta"
    }
  }
}

/// Parsed semantic release tag following the repository's distribution contract.
public struct ReleaseTag: Equatable, Hashable, Comparable, Sendable {
  /// Default Sparkle appcast feed URL for Notch Hub releases.
  public static let defaultFeedURLString =
    "https://github.com/p4cino/cmw-ai-apple/releases/download/appcast/appcast.xml"

  public let rawTag: String
  public let shortVersion: String
  public let major: Int
  public let minor: Int
  public let patch: Int
  public let prerelease: String?

  /// Parses tags matching `^v?([0-9]+)\.([0-9]+)\.([0-9]+)(?:-([0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*))?$`.
  public init?(tag: String) {
    guard !tag.isEmpty,
      tag.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x21 && $0.value <= 0x7E })
    else {
      return nil
    }

    let stripped = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    let parts = stripped.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    let corePart = parts[0]
    let prereleasePart: String?
    if parts.count == 2 {
      let candidate = String(parts[1])
      guard Self.isValidPrerelease(candidate) else { return nil }
      prereleasePart = candidate
    } else {
      prereleasePart = nil
    }

    let coreSegments = corePart.split(separator: ".", omittingEmptySubsequences: false)
    guard coreSegments.count == 3,
      let major = Self.parseVersionSegment(coreSegments[0]),
      let minor = Self.parseVersionSegment(coreSegments[1]),
      let patch = Self.parseVersionSegment(coreSegments[2])
    else {
      return nil
    }

    let offset = Self.stageOffset(for: prereleasePart)
    let (scaledPatch, multiplyOverflow) = patch.multipliedReportingOverflow(by: 10_000)
    let (_, addOverflow) = scaledPatch.addingReportingOverflow(offset)
    guard !multiplyOverflow, !addOverflow else {
      return nil
    }

    self.major = major
    self.minor = minor
    self.patch = patch
    self.prerelease = prereleasePart
    self.shortVersion = String(stripped)
    self.rawTag = "v\(stripped)"
  }

  public var channel: UpdateChannel {
    prerelease == nil ? .stable : .beta
  }

  public var bundleVersion: String {
    Self.computeBundleVersion(major: major, minor: minor, patch: patch, prerelease: prerelease)
  }

  public var dmgFilename: String {
    "NotchHub-\(shortVersion)-arm64.dmg"
  }

  public static func computeBundleVersion(
    major: Int,
    minor: Int,
    patch: Int,
    prerelease: String?
  ) -> String {
    let offset = stageOffset(for: prerelease)
    return "\(major).\(minor).\(patch * 10_000 + offset)"
  }

  public static func stageOffset(for prerelease: String?) -> Int {
    guard let prerelease, !prerelease.isEmpty else {
      return 9_999
    }

    let tokens = prerelease.split(separator: ".", omittingEmptySubsequences: false)
    let stage = tokens.first?.lowercased() ?? ""
    let base: Int
    switch stage {
    case "alpha", "a":
      base = 1_000
    case "beta", "b":
      base = 4_000
    case "rc":
      base = 7_000
    default:
      base = 500
    }

    let numberToken = tokens.dropFirst().first { token in
      !token.isEmpty && token.allSatisfy { $0 >= "0" && $0 <= "9" }
    }
    let number: Int
    if let numberToken {
      let parsed = Int(numberToken) ?? 999
      number = min(max(parsed, 0), 999)
    } else {
      number = 0
    }
    return base + number
  }

  public static func < (lhs: ReleaseTag, rhs: ReleaseTag) -> Bool {
    let lhsTuple = (lhs.major, lhs.minor, lhs.patch, stageOffset(for: lhs.prerelease))
    let rhsTuple = (rhs.major, rhs.minor, rhs.patch, stageOffset(for: rhs.prerelease))
    return lhsTuple < rhsTuple
  }

  private static func parseVersionSegment(_ segment: Substring) -> Int? {
    guard !segment.isEmpty,
      segment.allSatisfy({ $0 >= "0" && $0 <= "9" }),
      segment.count == 1 || segment.first != "0"
    else {
      return nil
    }
    return Int(segment)
  }

  private static func isValidPrerelease(_ prerelease: String) -> Bool {
    guard !prerelease.isEmpty else { return false }
    let tokens = prerelease.split(separator: ".", omittingEmptySubsequences: false)
    return tokens.allSatisfy { token in
      !token.isEmpty
        && token.allSatisfy {
          ($0 >= "0" && $0 <= "9") || ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z")
        }
    }
  }
}
