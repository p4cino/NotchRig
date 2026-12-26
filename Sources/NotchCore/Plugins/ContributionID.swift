import NotchPluginSDK

/// Identifies something a plugin contributed to the host, such as a command or a Live Activity.
public struct ContributionID: Hashable, Sendable {
  public let plugin: PluginID
  /// Unique within the plugin.
  public let key: String

  public init(plugin: PluginID, key: String) {
    self.plugin = plugin
    self.key = key
  }
}
