import Foundation
import NotchPluginSDK

/// Composition root of the core. The app creates one and registers its plugins with it.
@MainActor
public final class NotchHub {
  public let settings: NotchSettings
  public let activities: LiveActivityCoordinator
  public let commands: CommandPaletteRegistry
  public let plugins: PluginRegistry
  public let launchAtLogin: LaunchAtLoginController
  public let host = NotchHostModel()

  public init(
    store: any KeyValueStore,
    launchAtLogin: any LaunchAtLoginService = UnavailableLaunchAtLoginService()
  ) {
    settings = NotchSettings(store: store)
    activities = LiveActivityCoordinator(settings: settings)
    commands = CommandPaletteRegistry()
    plugins = PluginRegistry(
      settings: settings,
      activities: activities,
      commands: commands,
      store: store
    )
    self.launchAtLogin = LaunchAtLoginController(service: launchAtLogin)
  }

  /// Active Focus filter controlling plugin visibility and Live Activity filtering without
  /// modifying persisted `pluginOverrides`.
  public var focusPolicy: FocusFilterPolicy {
    get { activities.focusPolicy }
    set { activities.focusPolicy = newValue }
  }

  /// Active plugins visible under the current Focus filter, in registration order.
  public var visiblePluginEntries: [PluginRegistry.Entry] {
    let policy = activities.focusPolicy
    return plugins.entries.filter { $0.state == .active && policy.allows($0.manifest) }
  }

  /// Identifiers of active plugins visible under the current Focus filter.
  public var visiblePlugins: [PluginID] {
    visiblePluginEntries.map(\.id)
  }

  /// Current hover behavior derived from persisted user preferences.
  public var hoverConfiguration: HoverStateMachine.Configuration {
    HoverStateMachine.Configuration(
      opensOnHover: settings.values.triggerMode == .hoverAndClick,
      enterDwell: settings.values.hoverOpenDelay,
      exitGrace: settings.values.hoverCloseDelay
    )
  }

  /// Plugin shown in the expanded notch: the user's choice, else the publisher of the top Live
  /// Activity, else the first visible active plugin.
  public var expandedPlugin: PluginID? {
    let visible = visiblePlugins
    let candidates = [host.selectedPlugin, activities.ranked.first?.id.plugin]
    return candidates.compactMap(\.self).first(where: visible.contains) ?? visible.first
  }

  /// Moves the selection by `offset` tabs and stops at either end.
  public func selectPlugin(offsetBy offset: Int) {
    let visible = visiblePlugins
    guard let current = expandedPlugin.flatMap(visible.firstIndex) else { return }
    host.selectedPlugin = visible[min(max(current + offset, 0), visible.count - 1)]
  }

  // MARK: File drops

  /// Plugin that would receive files dropped now: the one in the expanded notch if it accepts
  /// files, else the first visible active plugin that does.
  public var fileDropTarget: PluginID? {
    let receivers = visiblePlugins.filter { plugins.activePlugin($0) is any FileDropReceiver }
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

  /// Whether any visible active plugin accepts dropped files. Reads only `plugins.entries` and
  /// `activities.focusPolicy`, so `PresentationObserver` does not re-evaluate when the user
  /// switches tabs.
  private var hasFileDropTarget: Bool {
    visiblePlugins.contains { plugins.activePlugin($0) is any FileDropReceiver }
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
