import Foundation
import NotchPluginSDK

/// Validation failures reported when parsing a community plugin catalog JSON document.
public enum ExternalPluginCatalogError: Error, Equatable, Sendable, CustomStringConvertible {
  case catalogTooLarge(Int)
  case invalidJSON(String)
  case unsupportedSchemaVersion(Int)
  case invalidID(String)
  case duplicateID(PluginID)
  case reservedID(PluginID)
  case invalidDisplayText(field: String, reason: String)
  case invalidCategory(String)
  case invalidPermission(String)
  case invalidSystemImage(String)
  case invalidVersion(field: String, value: String)
  case invalidURL(field: String, value: String)
  case invalidSHA256(String)

  public var description: String {
    switch self {
    case .catalogTooLarge(let count):
      "Catalog exceeds the \(ExternalPluginCatalog.maxCatalogBytes)-byte limit (\(count) bytes)."
    case .invalidJSON(let detail):
      "Invalid catalog JSON: \(detail)"
    case .unsupportedSchemaVersion(let version):
      "Unsupported catalog schema version \(version)."
    case .invalidID(let value):
      "Invalid plugin identifier '\(value)'."
    case .duplicateID(let id):
      "Duplicate plugin identifier '\(id.rawValue)' in catalog."
    case .reservedID(let id):
      "Plugin identifier '\(id.rawValue)' is reserved by a built-in plugin."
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
    case .invalidURL(let field, let value):
      "Invalid HTTPS URL for '\(field)': '\(value)'."
    case .invalidSHA256(let value):
      "Invalid SHA-256 digest '\(value)' (expected 64 lowercase hex characters)."
    }
  }
}

/// Validated serverless Git-based community plugin catalog (`Catalog/plugins.json`).
public struct ExternalPluginCatalog: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1
  public static let maxCatalogBytes = 256 * 1024
  public static let maxUpdatedAtLength = 64
  public static let maxAuthorLength = 64
  public static let maxLicenseLength = 64

  public let schemaVersion: Int
  public let updatedAt: String
  public let plugins: [Entry]

  public init(schemaVersion: Int, updatedAt: String, plugins: [Entry]) {
    self.schemaVersion = schemaVersion
    self.updatedAt = updatedAt
    self.plugins = plugins
  }

  /// A single validated community plugin listing.
  public struct Entry: Codable, Identifiable, Hashable, Sendable {
    public let id: PluginID
    public let name: String
    public let shortName: String?
    public let summary: String
    public let author: String
    public let category: PluginCategory
    public let systemImage: String
    public let version: String
    public let minSDKVersion: String
    public let repositoryURL: URL
    public let homepageURL: URL?
    public let license: String
    public let sha256: String?
    public let permissions: Set<PluginPermission>

    public init(
      id: PluginID,
      name: String,
      shortName: String? = nil,
      summary: String,
      author: String,
      category: PluginCategory,
      systemImage: String,
      version: String,
      minSDKVersion: String,
      repositoryURL: URL,
      homepageURL: URL? = nil,
      license: String,
      sha256: String? = nil,
      permissions: Set<PluginPermission> = []
    ) {
      self.id = id
      self.name = name
      self.shortName = shortName
      self.summary = summary
      self.author = author
      self.category = category
      self.systemImage = systemImage
      self.version = version
      self.minSDKVersion = minSDKVersion
      self.repositoryURL = repositoryURL
      self.homepageURL = homepageURL
      self.license = license
      self.sha256 = sha256
      self.permissions = permissions
    }

    public var effectiveShortName: String {
      shortName ?? name
    }

    /// Returns whether `hostVersion` can load a plugin targeting this entry's `minSDKVersion`.
    public func isCompatible(with hostVersion: NotchPluginSDKVersion = .current) -> Bool {
      guard let required = NotchPluginSDKVersion.parse(minSDKVersion) else {
        return false
      }
      return hostVersion.isCompatible(with: required)
    }

    private enum CodingKeys: String, CodingKey {
      case id
      case name
      case shortName
      case summary
      case author
      case category
      case systemImage
      case version
      case minSDKVersion
      case repositoryURL
      case homepageURL
      case license
      case sha256
      case permissions
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      id = PluginID(try container.decode(String.self, forKey: .id))
      name = try container.decode(String.self, forKey: .name)
      shortName = try container.decodeIfPresent(String.self, forKey: .shortName)
      summary = try container.decode(String.self, forKey: .summary)
      author = try container.decode(String.self, forKey: .author)
      category = try container.decode(PluginCategory.self, forKey: .category)
      systemImage = try container.decode(String.self, forKey: .systemImage)
      version = try container.decode(String.self, forKey: .version)
      minSDKVersion = try container.decode(String.self, forKey: .minSDKVersion)
      repositoryURL = try container.decode(URL.self, forKey: .repositoryURL)
      homepageURL = try container.decodeIfPresent(URL.self, forKey: .homepageURL)
      license = try container.decode(String.self, forKey: .license)
      sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
      permissions =
        try container.decodeIfPresent(Set<PluginPermission>.self, forKey: .permissions) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(id.rawValue, forKey: .id)
      try container.encode(name, forKey: .name)
      try container.encodeIfPresent(shortName, forKey: .shortName)
      try container.encode(summary, forKey: .summary)
      try container.encode(author, forKey: .author)
      try container.encode(category, forKey: .category)
      try container.encode(systemImage, forKey: .systemImage)
      try container.encode(version, forKey: .version)
      try container.encode(minSDKVersion, forKey: .minSDKVersion)
      try container.encode(repositoryURL, forKey: .repositoryURL)
      try container.encodeIfPresent(homepageURL, forKey: .homepageURL)
      try container.encode(license, forKey: .license)
      try container.encodeIfPresent(sha256, forKey: .sha256)
      try container.encode(permissions.sorted { $0.rawValue < $1.rawValue }, forKey: .permissions)
    }
  }

  /// Comparison between a catalog entry and locally discovered external plugins.
  public enum InstallStatus: Equatable, Sendable {
    case notInstalled
    case installed(version: String, trustStatus: ExternalPluginTrustStore.TrustStatus)
    case updateAvailable(installedVersion: String, catalogVersion: String)
  }

  /// Filters catalog entries by search query, optional category, and optional SDK compatibility.
  public func filter(
    query: String = "",
    category: PluginCategory? = nil,
    compatibleOnly: Bool = false,
    hostSDKVersion: NotchPluginSDKVersion = .current
  ) -> [Entry] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return plugins.filter { entry in
      if let category, entry.category != category {
        return false
      }
      if compatibleOnly, !entry.isCompatible(with: hostSDKVersion) {
        return false
      }
      guard !trimmed.isEmpty else { return true }
      return entry.name.localizedStandardContains(trimmed)
        || entry.summary.localizedStandardContains(trimmed)
        || entry.author.localizedStandardContains(trimmed)
        || entry.id.rawValue.localizedStandardContains(trimmed)
    }
  }

  /// Computes the install and update status of `entry` relative to locally managed plugins.
  public static func installStatus(
    for entry: Entry,
    installed: [ExternalPluginSupervisor.ManagedPlugin]
  ) -> InstallStatus {
    guard let match = installed.first(where: { $0.id == entry.id }) else {
      return .notInstalled
    }
    let installedVersionString = match.discovered.manifest.version
    if let installedVersion = NotchPluginSDKVersion.parse(installedVersionString),
      let catalogVersion = NotchPluginSDKVersion.parse(entry.version),
      installedVersion < catalogVersion
    {
      return .updateAvailable(
        installedVersion: installedVersionString,
        catalogVersion: entry.version
      )
    }
    return .installed(version: installedVersionString, trustStatus: match.trustStatus)
  }
}

/// Strictly decodes and validates `Catalog/plugins.json` data.
public enum ExternalPluginCatalogLoader {
  private struct RawCatalog: Decodable {
    let schemaVersion: Int
    let updatedAt: String
    let plugins: [RawEntry]
  }

  private struct RawEntry: Decodable {
    let id: String
    let name: String
    let shortName: String?
    let summary: String
    let author: String
    let category: String
    let systemImage: String
    let version: String
    let minSDKVersion: String
    let repositoryURL: String
    let homepageURL: String?
    let license: String
    let sha256: String?
    let permissions: [String]?
  }

  public static func decode(
    from data: Data,
    reservedIDs: Set<PluginID> = [],
    hostSDKVersion: NotchPluginSDKVersion = .current
  ) throws(ExternalPluginCatalogError) -> ExternalPluginCatalog {
    _ = hostSDKVersion
    guard data.count <= ExternalPluginCatalog.maxCatalogBytes else {
      throw .catalogTooLarge(data.count)
    }

    let raw: RawCatalog
    do {
      raw = try JSONDecoder().decode(RawCatalog.self, from: data)
    } catch {
      throw .invalidJSON(error.localizedDescription)
    }

    guard raw.schemaVersion == ExternalPluginCatalog.currentSchemaVersion else {
      throw .unsupportedSchemaVersion(raw.schemaVersion)
    }

    let updatedAt = try validateText(
      raw.updatedAt, field: "updatedAt", maxLength: ExternalPluginCatalog.maxUpdatedAtLength)

    var entries: [ExternalPluginCatalog.Entry] = []
    entries.reserveCapacity(raw.plugins.count)
    var seenIDs: Set<PluginID> = []

    for rawEntry in raw.plugins {
      let id = try validatePluginID(rawEntry.id)
      guard !reservedIDs.contains(id) else {
        throw .reservedID(id)
      }
      guard seenIDs.insert(id).inserted else {
        throw .duplicateID(id)
      }

      let name = try validateText(
        rawEntry.name, field: "name", maxLength: ExternalPluginManifest.maxNameLength)
      let shortName: String?
      if let rawShortName = rawEntry.shortName {
        shortName = try validateText(
          rawShortName, field: "shortName", maxLength: ExternalPluginManifest.maxShortNameLength)
      } else {
        shortName = nil
      }
      let summary = try validateText(
        rawEntry.summary, field: "summary", maxLength: ExternalPluginManifest.maxSummaryLength)
      let author = try validateText(
        rawEntry.author, field: "author", maxLength: ExternalPluginCatalog.maxAuthorLength)
      let license = try validateText(
        rawEntry.license, field: "license", maxLength: ExternalPluginCatalog.maxLicenseLength)

      guard let category = PluginCategory(rawValue: rawEntry.category) else {
        throw .invalidCategory(rawEntry.category)
      }

      let systemImage = try validateSystemImage(rawEntry.systemImage)

      guard NotchPluginSDKVersion.parse(rawEntry.version) != nil else {
        throw .invalidVersion(field: "version", value: rawEntry.version)
      }
      guard NotchPluginSDKVersion.parse(rawEntry.minSDKVersion) != nil else {
        throw .invalidVersion(field: "minSDKVersion", value: rawEntry.minSDKVersion)
      }

      let repositoryURL = try validateHTTPSURL(rawEntry.repositoryURL, field: "repositoryURL")
      let homepageURL: URL?
      if let rawHomepage = rawEntry.homepageURL {
        homepageURL = try validateHTTPSURL(rawHomepage, field: "homepageURL")
      } else {
        homepageURL = nil
      }

      let sha256: String?
      if let rawSHA256 = rawEntry.sha256 {
        sha256 = try validateSHA256(rawSHA256)
      } else {
        sha256 = nil
      }

      var permissions: Set<PluginPermission> = []
      for rawPermission in rawEntry.permissions ?? [] {
        guard let permission = PluginPermission(rawValue: rawPermission) else {
          throw .invalidPermission(rawPermission)
        }
        permissions.insert(permission)
      }

      entries.append(
        ExternalPluginCatalog.Entry(
          id: id,
          name: name,
          shortName: shortName,
          summary: summary,
          author: author,
          category: category,
          systemImage: systemImage,
          version: rawEntry.version,
          minSDKVersion: rawEntry.minSDKVersion,
          repositoryURL: repositoryURL,
          homepageURL: homepageURL,
          license: license,
          sha256: sha256,
          permissions: permissions
        )
      )
    }

    return ExternalPluginCatalog(
      schemaVersion: raw.schemaVersion,
      updatedAt: updatedAt,
      plugins: entries
    )
  }

  /// Validates that `url` is a strict `https://` URL with a host and no embedded credentials.
  public static func isValidHTTPSURL(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return false
    }
    guard components.scheme?.lowercased() == "https" else {
      return false
    }
    guard let host = components.host, !host.isEmpty else {
      return false
    }
    guard components.user == nil, components.password == nil else {
      return false
    }
    return true
  }

  private static func validateHTTPSURL(
    _ value: String, field: String
  ) throws(ExternalPluginCatalogError) -> URL {
    guard !containsDisallowedControlCharacters(value) else {
      throw .invalidURL(field: field, value: value)
    }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let url = URL(string: trimmed), isValidHTTPSURL(url) else {
      throw .invalidURL(field: field, value: value)
    }
    return url
  }

  private static func validatePluginID(_ value: String) throws(ExternalPluginCatalogError)
    -> PluginID
  {
    guard value.count >= ExternalPluginManifest.minIDLength,
      value.count <= ExternalPluginManifest.maxIDLength
    else {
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

  private static func validateText(
    _ value: String,
    field: String,
    maxLength: Int
  ) throws(ExternalPluginCatalogError) -> String {
    guard !containsDisallowedControlCharacters(value) else {
      throw .invalidDisplayText(field: field, reason: "contains disallowed control characters.")
    }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw .invalidDisplayText(field: field, reason: "must not be empty.")
    }
    guard trimmed.count <= maxLength else {
      throw .invalidDisplayText(
        field: field, reason: "exceeds maximum length of \(maxLength) characters.")
    }
    return trimmed
  }

  private static func containsDisallowedControlCharacters(_ value: String) -> Bool {
    value.unicodeScalars.contains { scalar in
      if CharacterSet.controlCharacters.contains(scalar) { return true }
      if scalar.properties.isBidiControl { return true }
      let category = scalar.properties.generalCategory
      return category == .format || category == .lineSeparator || category == .paragraphSeparator
    }
  }

  private static func validateSystemImage(_ value: String) throws(ExternalPluginCatalogError)
    -> String
  {
    guard !value.isEmpty, value.count <= ExternalPluginManifest.maxSystemImageLength else {
      throw .invalidSystemImage(value)
    }
    for scalar in value.unicodeScalars {
      guard isASCIIAlphaNum(scalar) || scalar == "." || scalar == "_" || scalar == "-" else {
        throw .invalidSystemImage(value)
      }
    }
    return value
  }

  private static func validateSHA256(_ value: String) throws(ExternalPluginCatalogError) -> String {
    guard value.utf8.count == 64 else {
      throw .invalidSHA256(value)
    }
    for byte in value.utf8 {
      let isDigit = byte >= 0x30 && byte <= 0x39
      let isLowerHex = byte >= 0x61 && byte <= 0x66
      guard isDigit || isLowerHex else {
        throw .invalidSHA256(value)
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
