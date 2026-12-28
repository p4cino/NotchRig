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
  /// Plugins hidden while the Focus is on: their tab, their commands and their non-critical
  /// activities. Nothing is stopped or disabled and no setting is written, so turning the Focus off
  /// brings everything back exactly as it was. A critical activity (a ringing timer, a call) still
  /// shows, and so does its button.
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

  /// Builds the policy from what the user chose for a Focus in System Settings. Plain values, so the
  /// App Intents layer only maps its entities to identifiers and the rule lives here. A missing or
  /// empty "only show" list means no allowlist; an empty hide list hides nothing.
  public init(
    timeSensitiveOnly: Bool,
    context: SmartContext?,
    hiddenCategories: [PluginCategory]?,
    hiddenPlugins: [PluginID]?,
    allowedPlugins: [PluginID]?
  ) {
    self.init(
      minimumPriority: timeSensitiveOnly ? .timeSensitive : .ambient,
      context: context,
      hiddenCategories: Set(hiddenCategories ?? []),
      hiddenPlugins: Set(hiddenPlugins ?? []),
      allowedPlugins: allowedPlugins.flatMap { $0.isEmpty ? nil : Set($0) }
    )
  }

  /// Plugins among `manifests` that this policy hides, plus every plugin it hides by identifier
  /// even when no manifest is known for it. For code that has only plugin identifiers, such as the
  /// Command Palette.
  public func hiddenPlugins(among manifests: [PluginManifest]) -> Set<PluginID> {
    hiddenPlugins.union(manifests.lazy.filter { !allows($0) }.map(\.id))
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
