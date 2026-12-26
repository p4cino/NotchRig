/// Stable reverse-DNS identifier of a plugin. It keys persisted settings, so never change it
/// after a plugin has shipped.
public struct PluginID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.init(rawValue: rawValue)
  }

  public var description: String { rawValue }
}

/// A user-visible macOS privacy permission that a plugin may need.
public enum PluginPermission: String, CaseIterable, Codable, Sendable {
  case accessibility
  case audioCapture
  case automation
  case bluetooth
  case calendars
  case camera
  case downloadsFolder
  case keychain
  case localNetwork
  case location
  case microphone
  case notifications
  case reminders
  case screenRecording
  case speechRecognition
}

/// Groups plugins in Settings › Plugins.
public enum PluginCategory: String, CaseIterable, Codable, Sendable {
  case communication
  case developer
  case media
  case productivity
  case system
}

/// Static description of a plugin, readable without creating an instance of it.
public struct PluginManifest: Identifiable, Hashable, Sendable {
  public let id: PluginID
  public let name: String
  /// Label of the plugin's tab, where space is tight. Same as `name` unless the plugin sets it.
  public let shortName: String
  public let summary: String
  public let category: PluginCategory
  /// SF Symbol name.
  public let systemImage: String
  public let isEnabledByDefault: Bool
  /// Every permission the plugin may ever ask for. Undeclared permissions are refused.
  public let permissions: Set<PluginPermission>

  public init(
    id: PluginID,
    name: String,
    shortName: String? = nil,
    summary: String,
    category: PluginCategory,
    systemImage: String,
    isEnabledByDefault: Bool = true,
    permissions: Set<PluginPermission> = []
  ) {
    self.id = id
    self.name = name
    self.shortName = shortName ?? name
    self.summary = summary
    self.category = category
    self.systemImage = systemImage
    self.isEnabledByDefault = isEnabledByDefault
    self.permissions = permissions
  }
}
