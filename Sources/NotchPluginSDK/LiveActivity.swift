import Foundation

/// How urgently a Live Activity competes for a visible slot in the notch.
public enum LiveActivityPriority: Int, Comparable, Codable, Sendable {
  /// Low-urgency background status shown when nothing higher competes.
  case ambient
  /// Default priority for ordinary ongoing events.
  case standard
  /// Elevated priority for imminent deadlines or active tasks.
  case timeSensitive
  /// Outranks Smart Context and passes every Focus filter. Reserve it for events the user would
  /// regret missing, such as an incoming call.
  case critical

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// What the user is currently doing. Matching activities are promoted in ranking.
public enum SmartContext: String, CaseIterable, Codable, Sendable {
  /// Coding, terminal, or developer tooling is frontmost.
  case development
  /// Explicit Focus mode favoring distraction-free work.
  case focus
  /// Media playback or editing app is frontmost.
  case media
  /// Video call or conferencing app is frontmost.
  case meeting
}

/// An ongoing event a plugin shows in the compact notch and expanded activity strip.
public struct LiveActivity: Hashable, Sendable {
  /// The value shown next to the icon.
  ///
  /// Time-based and visualizer cases describe what the host should animate, so plugins never
  /// publish once per frame or once per second.
  public enum Content: Hashable, Sendable {
    /// Static or occasionally updated short text label.
    case text(String)
    /// Normalized completion fraction rendered as a percentage (`0.0...1.0`).
    case progress(Double)
    /// System-animated countdown over the given date interval.
    case countdown(ClosedRange<Date>)
    /// System-animated elapsed timer counting up from `since`.
    case elapsed(since: Date)
    /// Host-rendered compact multi-bar audio visualizer.
    case audioVisualizer(AudioVisualizerSpec)
  }

  /// A button shown next to the content.
  ///
  /// It names one of the plugin's own commands instead of holding a closure, so an activity stays
  /// a comparable value and the button stops working once the command is withdrawn.
  public struct Action: Hashable, Sendable {
    /// Short button caption displayed in the compact notch and expanded header.
    public let title: String
    /// Key of a ``PluginCommand`` from the same plugin.
    public let commandKey: String

    /// Creates an activity action bound to a plugin command key.
    public init(title: String, commandKey: String) {
      self.title = title
      self.commandKey = commandKey
    }
  }

  /// Unique within the publishing plugin. Publishing the same key again updates the activity.
  public let key: String
  /// Human-readable activity title used for accessibility labels.
  public var title: String
  /// SF Symbol name displayed beside ``content``.
  public var systemImage: String
  /// Primary value displayed in the notch.
  public var content: Content
  /// Ranking urgency relative to other Live Activities.
  public var priority: LiveActivityPriority
  /// Smart Contexts in which this activity should be promoted.
  public var relevantContexts: Set<SmartContext>
  /// Optional single quick-action button mapped to a plugin command.
  public var action: Action?
  /// Optional encoded image data rendered as a compact thumbnail in place of ``systemImage``.
  ///
  /// When non-nil and decodable, the host displays the thumbnail instead of the SF Symbol; if
  /// `nil`, while decoding, or if decoding fails, the host falls back to ``systemImage``.
  public var thumbnailData: Data?

  /// Creates a Live Activity value.
  public init(
    key: String,
    title: String,
    systemImage: String,
    content: Content,
    priority: LiveActivityPriority = .standard,
    relevantContexts: Set<SmartContext> = [],
    action: Action? = nil,
    thumbnailData: Data? = nil
  ) {
    self.key = key
    self.title = title
    self.systemImage = systemImage
    self.content = content
    self.priority = priority
    self.relevantContexts = relevantContexts
    self.action = action
    self.thumbnailData = thumbnailData
  }
}
