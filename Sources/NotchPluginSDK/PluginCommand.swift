/// An action a plugin offers in the Command Palette.
public struct PluginCommand: Sendable {
  /// Unique within the plugin.
  public let key: String
  public let title: String
  /// Extra search terms that are not shown.
  public let keywords: [String]
  /// SF Symbol name.
  public let systemImage: String
  public let perform: @MainActor @Sendable () -> Void

  public init(
    key: String,
    title: String,
    keywords: [String] = [],
    systemImage: String,
    perform: @escaping @MainActor @Sendable () -> Void
  ) {
    self.key = key
    self.title = title
    self.keywords = keywords
    self.systemImage = systemImage
    self.perform = perform
  }
}
