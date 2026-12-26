import Foundation

/// How urgently a Live Activity competes for a visible slot.
public enum LiveActivityPriority: Int, Comparable, Codable, Sendable {
  case ambient
  case standard
  case timeSensitive
  /// Outranks Smart Context and passes every Focus filter. Reserve it for events the user would
  /// regret missing, such as an incoming call.
  case critical

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// What the user is currently doing. Matching activities are promoted.
public enum SmartContext: String, CaseIterable, Codable, Sendable {
  case development
  case focus
  case media
  case meeting
}

/// An ongoing event a plugin shows in the notch.
public struct LiveActivity: Hashable, Sendable {
  /// The value shown next to the icon.
  ///
  /// Time-based cases carry dates rather than formatted strings: the system animates them, so
  /// plugins never publish once per second.
  public enum Content: Hashable, Sendable {
    case text(String)
    case progress(Double)
    case countdown(ClosedRange<Date>)
    case elapsed(since: Date)
  }

  /// A button shown next to the content.
  ///
  /// It names one of the plugin's own commands instead of holding a closure, so an activity stays
  /// a comparable value and the button stops working once the command is withdrawn.
  public struct Action: Hashable, Sendable {
    public let title: String
    /// Key of a `PluginCommand` from the same plugin.
    public let commandKey: String

    public init(title: String, commandKey: String) {
      self.title = title
      self.commandKey = commandKey
    }
  }

  /// Unique within the publishing plugin. Publishing the same key again updates the activity.
  public let key: String
  public var title: String
  /// SF Symbol name.
  public var systemImage: String
  public var content: Content
  public var priority: LiveActivityPriority
  public var relevantContexts: Set<SmartContext>
  public var action: Action?

  public init(
    key: String,
    title: String,
    systemImage: String,
    content: Content,
    priority: LiveActivityPriority = .standard,
    relevantContexts: Set<SmartContext> = [],
    action: Action? = nil
  ) {
    self.key = key
    self.title = title
    self.systemImage = systemImage
    self.content = content
    self.priority = priority
    self.relevantContexts = relevantContexts
    self.action = action
  }
}
