import NotchPluginSDK

/// What the active macOS Focus lets through to the notch.
public struct FocusFilterPolicy: Hashable, Sendable {
  public static let unrestricted = Self()

  /// Activities below this priority are hidden. Critical activities always pass.
  public var minimumPriority: LiveActivityPriority
  /// Overrides the Smart Context inferred from the frontmost app.
  public var context: SmartContext?

  public init(minimumPriority: LiveActivityPriority = .ambient, context: SmartContext? = nil) {
    self.minimumPriority = minimumPriority
    self.context = context
  }

  public func allows(_ activity: LiveActivity) -> Bool {
    activity.priority >= minimumPriority
  }
}
