import Foundation
import NotchPluginSDK

/// Validation failures reported when parsing an external plugin's `manifest.json`.
public enum ExternalPluginValidationError: Error, Equatable, Sendable, CustomStringConvertible {
  case manifestTooLarge(Int)
  case invalidJSON(String)
  case invalidID(String)
  case invalidDisplayText(field: String, reason: String)
  case invalidCategory(String)
  case invalidPermission(String)
  case invalidSystemImage(String)
  case invalidVersion(field: String, value: String)
  case incompatibleSDK(required: NotchPluginSDKVersion, current: NotchPluginSDKVersion)
  case invalidExecutablePath(String)

  public var description: String {
    switch self {
    case .manifestTooLarge(let count):
      "manifest.json exceeds the \(ExternalPluginManifest.maxManifestBytes)-byte limit (\(count) bytes)."
    case .invalidJSON(let detail):
      "Invalid manifest.json: \(detail)"
    case .invalidID(let value):
      "Invalid plugin identifier '\(value)'."
    case .invalidDisplayText(let field, let reason):
      "Invalid '\(field)': \(reason)"
    case .invalidCategory(let value):
      "Unknown plugin category '\(value)'."
    case .invalidPermission(let value):
      "Unknown permission '\(value)'."
    case .invalidSystemImage(let value):
      "Invalid SF Symbol name '\(value)'."
    case .invalidVersion(let field, let value):
      "Invalid semantic version for '\(field)': '\(value)'."
    case .incompatibleSDK(let required, let current):
      "Requires NotchPluginSDK \(required), which is incompatible with host SDK \(current)."
    case .invalidExecutablePath(let value):
      "Invalid relative executable path '\(value)'."
    }
  }
}

/// Validated `manifest.json` schema for an external `.notchplugin` bundle.
public struct ExternalPluginManifest: Codable, Hashable, Sendable {
  public static let maxManifestBytes = 64 * 1024
  public static let maxIDLength = 128
  public static let minIDLength = 3
  public static let maxNameLength = 64
  public static let maxShortNameLength = 24
  public static let maxSummaryLength = 240
  public static let maxSystemImageLength = 64
  public static let maxExecutablePathLength = 256

  public let id: PluginID
  public let name: String
  public let shortName: String?
  public let summary: String
  public let category: PluginCategory
  public let systemImage: String
  public let version: String
  public let sdkVersion: String
  public let executable: String
  public let permissions: Set<PluginPermission>

  public init(
    id: PluginID,
    name: String,
    shortName: String? = nil,
    summary: String,
    category: PluginCategory,
    systemImage: String,
    version: String,
    sdkVersion: String,
    executable: String,
    permissions: Set<PluginPermission> = []
  ) {
    self.id = id
    self.name = name
    self.shortName = shortName
    self.summary = summary
    self.category = category
    self.systemImage = systemImage
    self.version = version
    self.sdkVersion = sdkVersion
    self.executable = executable
    self.permissions = permissions
  }

  /// Tab label for the plugin, defaulting to `name` when `shortName` is omitted.
  public var effectiveShortName: String {
    shortName ?? name
  }

  /// Converts this external manifest to a core `PluginManifest`.
  ///
  /// External plugins are always disabled by default until explicitly trusted by the user.
  public func toPluginManifest() -> PluginManifest {
    PluginManifest(
      id: id,
      name: name,
      shortName: effectiveShortName,
      summary: summary,
      category: category,
      systemImage: systemImage,
      isEnabledByDefault: false,
      permissions: permissions
    )
  }

  /// Decodes raw `manifest.json` bytes and validates every field and SDK compatibility requirement.
  public static func decodeAndValidate(
    from data: Data,
    currentSDKVersion: NotchPluginSDKVersion = .current
  ) throws(ExternalPluginValidationError) -> ExternalPluginManifest {
    guard data.count <= maxManifestBytes else {
      throw .manifestTooLarge(data.count)
    }

    let raw: RawManifest
    do {
      raw = try JSONDecoder().decode(RawManifest.self, from: data)
    } catch {
      throw .invalidJSON(error.localizedDescription)
    }

    return try validate(raw: raw, currentSDKVersion: currentSDKVersion)
  }

  /// Returns a validated, sanitized copy of `self` or throws describing the first violation.
  public func validated(
    currentSDKVersion: NotchPluginSDKVersion = .current
  ) throws(ExternalPluginValidationError) -> ExternalPluginManifest {
    let raw = RawManifest(
      id: id.rawValue,
      name: name,
      shortName: shortName,
      summary: summary,
      category: category.rawValue,
      systemImage: systemImage,
      version: version,
      sdkVersion: sdkVersion,
      executable: executable,
      permissions: permissions.map(\.rawValue).sorted()
    )
    return try Self.validate(raw: raw, currentSDKVersion: currentSDKVersion)
  }

  // MARK: - Codable (plain string `id`)

  private enum CodingKeys: String, CodingKey {
    case id
    case name
    case shortName
    case summary
    case category
    case systemImage
    case version
    case sdkVersion
    case executable
    case permissions
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let idString = try container.decode(String.self, forKey: .id)
    id = PluginID(idString)
    name = try container.decode(String.self, forKey: .name)
    shortName = try container.decodeIfPresent(String.self, forKey: .shortName)
    summary = try container.decode(String.self, forKey: .summary)
    category = try container.decode(PluginCategory.self, forKey: .category)
    systemImage = try container.decode(String.self, forKey: .systemImage)
    version = try container.decode(String.self, forKey: .version)
    sdkVersion = try container.decode(String.self, forKey: .sdkVersion)
    executable = try container.decode(String.self, forKey: .executable)
    permissions =
      try container.decodeIfPresent(Set<PluginPermission>.self, forKey: .permissions) ?? []
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id.rawValue, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encodeIfPresent(shortName, forKey: .shortName)
    try container.encode(summary, forKey: .summary)
    try container.encode(category, forKey: .category)
    try container.encode(systemImage, forKey: .systemImage)
    try container.encode(version, forKey: .version)
    try container.encode(sdkVersion, forKey: .sdkVersion)
    try container.encode(executable, forKey: .executable)
    try container.encode(permissions.sorted { $0.rawValue < $1.rawValue }, forKey: .permissions)
  }

  // MARK: - Internal validation helpers

  private struct RawManifest: Decodable {
    let id: String
    let name: String
    let shortName: String?
    let summary: String
    let category: String
    let systemImage: String
    let version: String
    let sdkVersion: String
    let executable: String
    let permissions: [String]?
  }

  private static func validate(
    raw: RawManifest,
    currentSDKVersion: NotchPluginSDKVersion
  ) throws(ExternalPluginValidationError) -> ExternalPluginManifest {
    let validatedID = try validatePluginID(raw.id)
    let cleanName = try sanitizeDisplayText(
      raw.name, field: "name", maxLength: maxNameLength)
    let cleanShortName: String?
    if let shortName = raw.shortName {
      cleanShortName = try sanitizeDisplayText(
        shortName, field: "shortName", maxLength: maxShortNameLength)
    } else {
      cleanShortName = nil
    }
    let cleanSummary = try sanitizeDisplayText(
      raw.summary, field: "summary", maxLength: maxSummaryLength)

    guard let category = PluginCategory(rawValue: raw.category) else {
      throw .invalidCategory(raw.category)
    }

    let cleanSystemImage = try validateSystemImage(raw.systemImage)

    guard NotchPluginSDKVersion.parse(raw.version) != nil else {
      throw .invalidVersion(field: "version", value: raw.version)
    }

    guard let requiredSDK = NotchPluginSDKVersion.parse(raw.sdkVersion) else {
      throw .invalidVersion(field: "sdkVersion", value: raw.sdkVersion)
    }
    guard currentSDKVersion.isCompatible(with: requiredSDK) else {
      throw .incompatibleSDK(required: requiredSDK, current: currentSDKVersion)
    }

    let validatedExecutable = try validateExecutablePath(raw.executable)

    var permissionSet: Set<PluginPermission> = []
    for rawPermission in raw.permissions ?? [] {
      guard let permission = PluginPermission(rawValue: rawPermission) else {
        throw .invalidPermission(rawPermission)
      }
      permissionSet.insert(permission)
    }

    return ExternalPluginManifest(
      id: validatedID,
      name: cleanName,
      shortName: cleanShortName,
      summary: cleanSummary,
      category: category,
      systemImage: cleanSystemImage,
      version: raw.version,
      sdkVersion: raw.sdkVersion,
      executable: validatedExecutable,
      permissions: permissionSet
    )
  }

  private static func validatePluginID(_ value: String) throws(ExternalPluginValidationError)
    -> PluginID
  {
    guard value.count >= minIDLength, value.count <= maxIDLength else {
      throw .invalidID(value)
    }
    let segments = value.split(separator: ".", omittingEmptySubsequences: false)
    guard segments.count >= 2 else {
      throw .invalidID(value)
    }
    for segment in segments {
      guard !segment.isEmpty, let first = segment.unicodeScalars.first, isASCIIAlphaNum(first)
      else {
        throw .invalidID(value)
      }
      for scalar in segment.unicodeScalars {
        guard isASCIIAlphaNum(scalar) || scalar == "-" || scalar == "_" else {
          throw .invalidID(value)
        }
      }
    }
    return PluginID(value)
  }

  static func sanitizeDisplayText(
    _ value: String,
    field: String,
    maxLength: Int,
    allowNewlines: Bool = false
  ) throws(ExternalPluginValidationError) -> String {
    let stripped = stripControlCharacters(from: value, allowNewlines: allowNewlines)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !stripped.isEmpty else {
      throw .invalidDisplayText(field: field, reason: "must not be empty.")
    }
    guard stripped.count <= maxLength else {
      throw .invalidDisplayText(
        field: field, reason: "exceeds maximum length of \(maxLength) characters.")
    }
    return stripped
  }

  static func stripControlCharacters(
    from value: String,
    allowNewlines: Bool = false,
    allowEmojiZWJ: Bool = true
  ) -> String {
    let filtered = value.unicodeScalars.filter { scalar in
      if allowNewlines && scalar == "\n" { return true }
      if allowEmojiZWJ && scalar.value == 0x200D { return true }
      if CharacterSet.controlCharacters.contains(scalar) { return false }
      if scalar.properties.isBidiControl { return false }
      let category = scalar.properties.generalCategory
      if category == .format || category == .lineSeparator || category == .paragraphSeparator {
        return false
      }
      return true
    }
    return String(String.UnicodeScalarView(filtered))
  }

  private static func validateSystemImage(_ value: String) throws(ExternalPluginValidationError)
    -> String
  {
    guard !value.isEmpty, value.count <= maxSystemImageLength else {
      throw .invalidSystemImage(value)
    }
    for scalar in value.unicodeScalars {
      guard isASCIIAlphaNum(scalar) || scalar == "." || scalar == "_" || scalar == "-" else {
        throw .invalidSystemImage(value)
      }
    }
    return value
  }

  private static func validateExecutablePath(_ value: String)
    throws(ExternalPluginValidationError) -> String
  {
    guard !value.isEmpty, value.count <= maxExecutablePathLength else {
      throw .invalidExecutablePath(value)
    }
    guard !value.hasPrefix("/"), !value.hasSuffix("/"), !value.contains("\\") else {
      throw .invalidExecutablePath(value)
    }
    for scalar in value.unicodeScalars {
      guard
        !CharacterSet.controlCharacters.contains(scalar),
        !scalar.properties.isBidiControl,
        scalar.properties.generalCategory != .format,
        scalar.properties.generalCategory != .lineSeparator,
        scalar.properties.generalCategory != .paragraphSeparator
      else {
        throw .invalidExecutablePath(value)
      }
    }
    let segments = value.split(separator: "/", omittingEmptySubsequences: false)
    guard !segments.isEmpty else {
      throw .invalidExecutablePath(value)
    }
    for segment in segments {
      guard !segment.isEmpty, segment != ".", segment != ".." else {
        throw .invalidExecutablePath(value)
      }
    }
    return value
  }

  private static func isASCIIAlphaNum(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    return (value >= 0x30 && value <= 0x39)
      || (value >= 0x41 && value <= 0x5A)
      || (value >= 0x61 && value <= 0x7A)
  }
}
