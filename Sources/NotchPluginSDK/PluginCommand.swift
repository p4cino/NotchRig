/// An action a plugin offers in the Command Palette.
///
/// Commands are matched case- and diacritic-insensitively against ``title`` and ``keywords``.
/// A Live Activity's ``LiveActivity/Action`` may reference a command by its ``key``.
public struct PluginCommand: Sendable {
  /// Unique within the publishing plugin.
  public let key: String
  /// Human-readable action name displayed in the Command Palette.
  public let title: String
  /// Extra search terms that are not shown.
  public let keywords: [String]
  /// SF Symbol name shown beside ``title``.
  public let systemImage: String
  /// Action executed on the main actor when the user selects this command.
  public let perform: @MainActor @Sendable () -> Void

  /// Creates a Command Palette action.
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
