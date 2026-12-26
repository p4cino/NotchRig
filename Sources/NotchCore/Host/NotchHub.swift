import NotchPluginSDK

/// Composition root of the core. The app creates one and registers its plugins with it.
@MainActor
public final class NotchHub {
  public let settings: NotchSettings
  public let activities: LiveActivityCoordinator
  public let commands: CommandPaletteRegistry
  public let plugins: PluginRegistry
  public let host = NotchHostModel()

  public init(store: any KeyValueStore) {
    settings = NotchSettings(store: store)
    activities = LiveActivityCoordinator(settings: settings)
    commands = CommandPaletteRegistry()
    plugins = PluginRegistry(
      settings: settings,
      activities: activities,
      commands: commands,
      store: store
    )
  }

  /// Plugin shown in the expanded notch: the user's choice, else the publisher of the top Live
  /// Activity, else the first active plugin.
  public var expandedPlugin: PluginID? {
    let active = activePlugins
    let candidates = [host.selectedPlugin, activities.ranked.first?.id.plugin]
    return candidates.compactMap(\.self).first(where: active.contains) ?? active.first
  }

  /// Moves the selection by `offset` tabs and stops at either end.
  public func selectPlugin(offsetBy offset: Int) {
    let active = activePlugins
    guard let current = expandedPlugin.flatMap(active.firstIndex) else { return }
    host.selectedPlugin = active[min(max(current + offset, 0), active.count - 1)]
  }

  /// Runs the command behind the activity's button. Returns `false` if there is none any more.
  @discardableResult
  public func performAction(of item: PublishedActivity) -> Bool {
    guard let action = item.activity.action else { return false }
    return commands.perform(ContributionID(plugin: item.id.plugin, key: action.commandKey))
  }

  private var activePlugins: [PluginID] {
    plugins.entries.filter { $0.state == .active }.map(\.id)
  }

  /// Geometry of the display that hosts the notch, or `nil` while no display is connected.
  public var geometry: NotchGeometry? {
    settings.values.displayPolicy
      .display(among: host.displays, pointer: host.pointer)
      .map(NotchGeometry.init)
  }

  /// How the notch window must look right now, or `nil` while no display is connected.
  public var presentation: NotchPresentation? {
    geometry.map {
      NotchPresentation(
        geometry: $0,
        mode: host.mode,
        hasActivities: !activities.visible.isEmpty,
        settings: settings.values
      )
    }
  }
}
