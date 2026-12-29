/// Stable reverse-DNS identifier of a plugin. It keys persisted settings, so never change it
/// after a plugin has shipped.
public struct PluginID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
  /// The reverse-DNS string backing this identifier (for example, `"com.example.timer"`).
  public let rawValue: String

  /// Creates an identifier from its raw reverse-DNS string.
  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  /// Convenience initializer matching ``init(rawValue:)``.
  public init(_ rawValue: String) {
    self.init(rawValue: rawValue)
  }

  public var description: String { rawValue }
}

/// A user-visible macOS privacy permission that a plugin may request.
///
/// Every permission a plugin might prompt for must be declared in ``PluginManifest/permissions``.
/// Requests for undeclared permissions are rejected by ``PluginContext/requestAccess(to:using:)``.
public enum PluginPermission: String, CaseIterable, Codable, Sendable {
  /// Accessibility control (for example, window management or global keyboard events).
  case accessibility
  /// System audio capture via ScreenCaptureKit or Core Audio taps.
  case audioCapture
  /// Apple Events automation targeting other apps.
  case automation
  /// Bluetooth accessory discovery or battery queries.
  case bluetooth
  /// Read/write access to Calendar events.
  case calendars
  /// Camera video capture.
  case camera
  /// Access to the user's Downloads directory.
  case downloadsFolder
  /// Storage of credentials or tokens in the macOS Keychain.
  case keychain
  /// Local network peer discovery and socket communication.
  case localNetwork
  /// Location Services access.
  case location
  /// Microphone audio capture.
  case microphone
  /// Posting user notifications.
  case notifications
  /// Read/write access to Reminders.
  case reminders
  /// Screen capture or screen recording.
  case screenRecording
  /// On-device or remote speech recognition.
  case speechRecognition
}

/// Groups plugins in Settings › Plugins and allows Focus filters to hide whole categories.
public enum PluginCategory: String, CaseIterable, Codable, Sendable {
  /// Messaging, calls, and sharing tools.
  case communication
  /// Coding, git, issue tracking, and terminal utilities.
  case developer
  /// Music players, lyrics, waveforms, and audio controls.
  case media
  /// Timers, calendars, tasks, files, and everyday utilities.
  case productivity
  /// Battery, monitors, display, hardware, and system controls.
  case system
}

/// Describes a shared expanded-notch tab that groups related plugins together.
public struct PluginTabGroup: Hashable, Codable, Sendable {
  /// Stable reverse-DNS identifier for the tab group.
  public let id: String
  /// Full display name of the shared tab.
  public let name: String
  /// Compact tab label where space is tight. Same as ``name`` unless set explicitly.
  public let shortName: String
  /// SF Symbol name representing the shared tab.
  public let systemImage: String

  /// Creates a tab group descriptor.
  public init(id: String, name: String, shortName: String? = nil, systemImage: String) {
    self.id = id
    self.name = name
    self.shortName = shortName ?? name
    self.systemImage = systemImage
  }
}

/// Static description of a plugin, readable without creating an instance of it.
public struct PluginManifest: Identifiable, Hashable, Sendable {
  /// Stable reverse-DNS identifier for the plugin.
  public let id: PluginID
  /// Full display name shown in Settings › Plugins and accessibility labels.
  public let name: String
  /// Label of the plugin's tab, where space is tight. Same as `name` unless the plugin sets it.
  public let shortName: String
  /// One-line description of what the plugin does.
  public let summary: String
  /// Category used to group the plugin in Settings › Plugins.
  public let category: PluginCategory
  /// SF Symbol name representing the plugin in tabs and Settings.
  public let systemImage: String
  /// Whether the plugin starts enabled for users who have not explicitly toggled it.
  /// External plugins are always disabled until explicitly trusted by the user.
  public let isEnabledByDefault: Bool
  /// Every permission the plugin may ever ask for. Undeclared permissions are refused.
  public let permissions: Set<PluginPermission>
  /// Optional tab group merging this plugin with peers sharing the same ``PluginTabGroup/id``.
  public let tabGroup: PluginTabGroup?

  /// Creates a plugin manifest.
  public init(
    id: PluginID,
    name: String,
    shortName: String? = nil,
    summary: String,
    category: PluginCategory,
    systemImage: String,
    isEnabledByDefault: Bool = true,
    permissions: Set<PluginPermission> = [],
    tabGroup: PluginTabGroup? = nil
  ) {
    self.id = id
    self.name = name
    self.shortName = shortName ?? name
    self.summary = summary
    self.category = category
    self.systemImage = systemImage
    self.isEnabledByDefault = isEnabledByDefault
    self.permissions = permissions
    self.tabGroup = tabGroup
  }
}
