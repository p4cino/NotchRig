/// Semantic version of `NotchPluginSDK` used to verify compatibility between the Notch Hub host
/// and external plugins.
///
/// Compatibility follows these rules:
/// - Major versions must match (`current.major == required.major`).
/// - For pre-1.0 versions (`major == 0`), minor versions must match exactly because minor bumps may
///   contain breaking changes.
/// - For 1.0 and later (`major >= 1`), the host supports any required minor version less than or
///   equal to its own (`required.minor <= current.minor`).
///
/// When encoded as JSON via `Codable`, values use `{ "major": Int, "minor": Int, "patch": Int }`.
/// External plugin `manifest.json` files store versions as `"MAJOR.MINOR.PATCH"` strings parsed
/// with ``parse(_:)``.
public struct NotchPluginSDKVersion: Comparable, Codable, Hashable, Sendable,
  CustomStringConvertible
{
  /// The SDK version implemented by this build of Notch Hub.
  public static let current = NotchPluginSDKVersion(major: 1, minor: 2, patch: 0)

  /// Breaking API generation number.
  public let major: Int
  /// Backwards-compatible feature addition number.
  public let minor: Int
  /// Backwards-compatible bug fix number.
  public let patch: Int

  /// Creates a semantic version from non-negative major, minor, and patch components.
  public init(major: Int, minor: Int, patch: Int) {
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  /// Canonical `"MAJOR.MINOR.PATCH"` representation.
  public var description: String {
    "\(major).\(minor).\(patch)"
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.major != rhs.major { return lhs.major < rhs.major }
    if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
    return lhs.patch < rhs.patch
  }

  /// Returns whether a host implementing `self` can safely load a plugin targeting `required`.
  ///
  /// - Returns: `true` when both versions have non-negative components, share the same `major`,
  ///   and either `major == 0` with identical `minor`, or `major >= 1` with
  ///   `required.minor <= minor`.
  public func isCompatible(with required: NotchPluginSDKVersion) -> Bool {
    guard
      major >= 0, minor >= 0, patch >= 0,
      required.major >= 0, required.minor >= 0, required.patch >= 0
    else {
      return false
    }
    guard major == required.major else {
      return false
    }
    if major == 0 {
      return minor == required.minor
    }
    return required.minor <= minor
  }

  /// Parses a strict `"MAJOR.MINOR.PATCH"` semantic version string.
  ///
  /// Rejects whitespace, `v` prefixes, pre-release/build suffixes, missing or extra components,
  /// non-ASCII digits, negative numbers, and leading zeros on multi-digit components (such as
  /// `"01"`).
  public static func parse(_ string: String) -> NotchPluginSDKVersion? {
    let parts = string.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    guard
      let major = parseComponent(parts[0]),
      let minor = parseComponent(parts[1]),
      let patch = parseComponent(parts[2])
    else {
      return nil
    }
    return NotchPluginSDKVersion(major: major, minor: minor, patch: patch)
  }

  private static func parseComponent(_ slice: Substring) -> Int? {
    guard !slice.isEmpty else { return nil }
    if slice.count > 1, slice.first == "0" { return nil }
    for scalar in slice.unicodeScalars {
      guard scalar.value >= 0x30, scalar.value <= 0x39 else { return nil }
    }
    return Int(slice)
  }
}
