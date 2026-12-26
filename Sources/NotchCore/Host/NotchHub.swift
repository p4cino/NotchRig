import Foundation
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

  // MARK: File drops

  /// Plugin that would receive files dropped now: the one in the expanded notch if it accepts
  /// files, else the first active plugin that does.
  public var fileDropTarget: PluginID? {
    let receivers = activePlugins.filter { plugins.activePlugin($0) is any FileDropReceiver }
    return [expandedPlugin].compactMap(\.self).first(where: receivers.contains) ?? receivers.first
  }

  /// Expands the notch on the plugin that accepts files. Returns `false` if the drag is not
  /// welcome.
  public func fileDragEntered() -> Bool {
    guard host.mode != .commandPalette, let target = fileDropTarget else { return false }
    host.expand()
    if host.selectedPlugin != target {
      host.selectedPlugin = target
    }
    return true
  }

  /// Returns `false` if no active plugin took the files.
  public func receiveDroppedFiles(_ urls: [URL]) -> Bool {
    guard
      host.mode != .commandPalette,
      !urls.isEmpty,
      let receiver = fileDropTarget.flatMap(plugins.activePlugin) as? any FileDropReceiver
    else { return false }
    receiver.receiveDroppedFiles(urls)
    return true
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

  /// Whether any active plugin accepts dropped files. Reads only `plugins.entries`, so
  /// `PresentationObserver` does not re-evaluate when the user switches tabs.
  private var hasFileDropTarget: Bool {
    activePlugins.contains { plugins.activePlugin($0) is any FileDropReceiver }
  }

  /// Geometry of the display that hosts the notch, or `nil` while no display is connected.
  public var geometry: NotchGeometry? {
    settings.values.displayPolicy
      .display(among: host.displays, pointer: host.pointer)
      .map(NotchGeometry.init)
  }

  var hoverZones: HoverZones? {
    geometry?.hoverZones(hasActivities: !activities.visible.isEmpty)
  }

  /// How the notch window must look right now, or `nil` while no display is connected.
  public var presentation: NotchPresentation? {
    geometry.map {
      NotchPresentation(
        geometry: $0,
        mode: host.mode,
        hasActivities: !activities.visible.isEmpty,
        hasFileDropTarget: hasFileDropTarget,
        settings: settings.values
      )
    }
  }
}
