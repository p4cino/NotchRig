import NotchPluginSDK

/// What the active macOS Focus lets through to the notch.
public struct FocusFilterPolicy: Hashable, Sendable {
  public static let unrestricted = Self()

  /// Activities below this priority are hidden. Critical activities always pass.
  public var minimumPriority: LiveActivityPriority
  /// Overrides the Smart Context inferred from the frontmost app.
  public var context: SmartContext?
  /// Plugin categories whose plugins and non-critical activities are hidden.
  public var hiddenCategories: Set<PluginCategory>
  /// Plugins whose non-critical activities are hidden.
  public var hiddenPlugins: Set<PluginID>
  /// When non-nil, only listed plugins pass unless hidden by `hiddenCategories` or `hiddenPlugins`.
  public var allowedPlugins: Set<PluginID>?

  public var isRestricted: Bool { self != .unrestricted }

  public init(
    minimumPriority: LiveActivityPriority = .ambient,
    context: SmartContext? = nil,
    hiddenCategories: Set<PluginCategory> = [],
    hiddenPlugins: Set<PluginID> = [],
    allowedPlugins: Set<PluginID>? = nil
  ) {
    self.minimumPriority = minimumPriority
    self.context = context
    self.hiddenCategories = hiddenCategories
    self.hiddenPlugins = hiddenPlugins
    self.allowedPlugins = allowedPlugins
  }

  public func allows(_ activity: LiveActivity) -> Bool {
    activity.priority == .critical || activity.priority >= minimumPriority
  }

  public func allows(plugin id: PluginID, category: PluginCategory? = nil) -> Bool {
    if hiddenPlugins.contains(id) {
      return false
    }
    if let category, hiddenCategories.contains(category) {
      return false
    }
    if let allowedPlugins, !allowedPlugins.contains(id) {
      return false
    }
    return true
  }

  public func allows(_ manifest: PluginManifest) -> Bool {
    allows(plugin: manifest.id, category: manifest.category)
  }

  public func allows(
    _ activity: LiveActivity,
    from plugin: PluginID,
    category: PluginCategory? = nil
  ) -> Bool {
    if activity.priority == .critical {
      return true
    }
    return activity.priority >= minimumPriority && allows(plugin: plugin, category: category)
  }
}
