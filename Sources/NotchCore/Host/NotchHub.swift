import Foundation
import NotchPluginSDK

/// One tab in the expanded notch: either a single standalone plugin or a group of plugins sharing a
/// ``PluginTabGroup``.
public struct NotchTab: Identifiable, Hashable, Sendable {
  public let id: String
  public let name: String
  public let shortName: String
  public let systemImage: String
  public let members: [PluginRegistry.Entry]
  public let showsMemberPicker: Bool

  public init(
    id: String,
    name: String,
    shortName: String,
    systemImage: String,
    members: [PluginRegistry.Entry],
    showsMemberPicker: Bool = false
  ) {
    self.id = id
    self.name = name
    self.shortName = shortName
    self.systemImage = systemImage
    self.members = members
    self.showsMemberPicker = showsMemberPicker
  }

  public var primaryPluginID: PluginID { members[0].id }

  public func contains(_ pluginID: PluginID) -> Bool {
    members.contains { $0.id == pluginID }
  }

  public func preferredPluginID(selected: PluginID?, topActivityPlugin: PluginID?) -> PluginID {
    if let selected, contains(selected) { return selected }
    if let topActivityPlugin, contains(topActivityPlugin) { return topActivityPlugin }
    return primaryPluginID
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(id)
    hasher.combine(name)
    hasher.combine(shortName)
    hasher.combine(systemImage)
    hasher.combine(showsMemberPicker)
    for member in members {
      hasher.combine(member.manifest)
      switch member.state {
      case .disabled:
        hasher.combine(0)
      case .active:
        hasher.combine(1)
      case .failed(let reason):
        hasher.combine(2)
        hasher.combine(reason)
      }
    }
  }
}

/// Composition root of the core. The app creates one and registers its plugins with it.
@MainActor
public final class NotchHub {
  public let settings: NotchSettings
  public let activities: LiveActivityCoordinator
  public let commands: CommandPaletteRegistry
  public let audioChannels: AudioLevelChannelRegistry
  public let plugins: PluginRegistry
  public let externalPlugins: ExternalPluginSupervisor
  public let launchAtLogin: LaunchAtLoginController
  public let globalShortcut: GlobalShortcutController
  public let settingsNavigation = SettingsNavigation()
  public let host = NotchHostModel()

  /// The group each built-in plugin was registered in, which the onboarding lists them by. Set by
  /// the app after it registers its plugins.
  public var onboardingGroups: [PluginID: OnboardingGroup] = [:]
  /// Opens the onboarding window. Set by the app; `nil` where there is no window to open.
  public var onboardingPresenter: (@MainActor () -> Void)?
  /// Opens the Settings window. Set by the app; `nil` where there is no window to open.
  public var settingsPresenter: (@MainActor () -> Void)?

  public init(
    store: any KeyValueStore,
    launchAtLogin: any LaunchAtLoginService = UnavailableLaunchAtLoginService(),
    globalShortcutRegistrar: any GlobalHotkeyRegistrar = UnavailableGlobalHotkeyRegistrar(),
    externalPluginsDirectory: URL? = nil,
    externalPluginProcessHost: (any ExternalPluginProcessHost)? = nil
  ) {
    settings = NotchSettings(store: store)
    activities = LiveActivityCoordinator(settings: settings)
    commands = CommandPaletteRegistry()
    audioChannels = AudioLevelChannelRegistry()
    plugins = PluginRegistry(
      settings: settings,
      activities: activities,
      commands: commands,
      store: store,
      audioChannels: audioChannels
    )
    let trustStore = ExternalPluginTrustStore(store: store)
    let registry = plugins
    externalPlugins = ExternalPluginSupervisor(
      pluginsDirectory: externalPluginsDirectory,
      trustStore: trustStore,
      processHost: externalPluginProcessHost ?? UnavailableExternalPluginProcessHost(),
      activities: activities,
      commands: commands,
      store: store,
      reservedIDsProvider: { Set(registry.entries.map(\.id)) }
    )
    self.launchAtLogin = LaunchAtLoginController(service: launchAtLogin)
    globalShortcut = GlobalShortcutController(
      settings: settings,
      registrar: globalShortcutRegistrar
    )
    plugins.openPluginSettingsHandler = { [weak self] plugin, reason in
      self?.openPluginSettings(for: plugin, reason: reason)
    }
  }

  /// A fresh onboarding over the plugins registered so far.
  public func makeOnboardingController() -> OnboardingController {
    OnboardingController(plugins: plugins, settings: settings, groups: onboardingGroups)
  }

  /// Opens the onboarding window, for the button in Settings.
  public func presentOnboarding() {
    onboardingPresenter?()
  }

  /// Opens Settings › Plugins focused on `plugin`, collapsing the notch first if it is open.
  public func openPluginSettings(for plugin: PluginID, reason: String? = nil) {
    settingsNavigation.focusPlugin(
      plugin,
      reason: reason,
      isCurrentlyEnabled: plugins.isEnabled(plugin)
    )
    if host.mode != .compact {
      host.collapse()
    }
    settingsPresenter?()
  }

  /// Active Focus filter controlling plugin visibility and Live Activity filtering without
  /// modifying persisted `pluginOverrides`.
  public var focusPolicy: FocusFilterPolicy {
    get { activities.focusPolicy }
    set { activities.focusPolicy = newValue }
  }

  /// Display that hosts the notch: the one the display policy picks, or `nil` while no display is
  /// connected.
  public var hostDisplay: DisplayMetrics? {
    settings.values.displayPolicy.display(among: host.displays, pointer: host.pointer)
  }

  /// Settings that apply on the hosting display: the global ones with that display's overrides laid
  /// over them.
  public var hostSettings: EffectiveDisplaySettings {
    settings.effective(forDisplay: hostDisplay?.stableID)
  }

  /// Active plugins (built-in and running external) visible under the current Focus filter and not
  /// hidden on the hosting display, in registration order followed by sorted external plugins.
  public var visiblePluginEntries: [PluginRegistry.Entry] {
    let policy = activities.focusPolicy
    let hidden = hostSettings.hiddenPlugins
    let builtIn = plugins.entries.filter {
      $0.state == .active && policy.allows($0.manifest) && !hidden.contains($0.id.rawValue)
    }
    let external = externalPlugins.visibleRunningPlugins(under: policy)
      .filter { !hidden.contains($0.manifest.id.rawValue) }
      .map { PluginRegistry.Entry(manifest: $0.manifest, state: .active) }
    return builtIn + external
  }

  /// Every active plugin (built-in and running external) that can be shown or hidden per display,
  /// ignoring the per-display and Focus filters. For the per-display plugin list in Settings.
  public var assignablePluginEntries: [PluginRegistry.Entry] {
    let builtIn = plugins.entries.filter { $0.state == .active }
    let external = externalPlugins.visibleRunningPlugins(under: .unrestricted).map {
      PluginRegistry.Entry(manifest: $0.manifest, state: .active)
    }
    return builtIn + external
  }

  /// Manifests the Focus filter can offer to hide: every built-in plugin, enabled or not, and every
  /// discovered external plugin, running or not.
  public var focusSelectablePlugins: [PluginManifest] {
    plugins.entries.map(\.manifest) + externalPlugins.managedPlugins.map(\.manifest)
  }

  /// Identifiers of active plugins visible under the current Focus filter on the hosting display.
  public var visiblePlugins: [PluginID] {
    visiblePluginEntries.map(\.id)
  }

  /// Current hover behavior derived from the hosting display's trigger mode and the user's delays.
  public var hoverConfiguration: HoverStateMachine.Configuration {
    HoverStateMachine.Configuration(
      opensOnHover: hostSettings.triggerMode == .hoverAndClick,
      enterDwell: settings.values.hoverOpenDelay,
      exitGrace: settings.values.hoverCloseDelay
    )
  }

  /// Live Activities of plugins not hidden on the hosting display, most significant first.
  public var rankedActivities: [PublishedActivity] {
    let hidden = hostSettings.hiddenPlugins
    return activities.ranked.filter { !hidden.contains($0.id.plugin.rawValue) }
  }

  /// Live Activities shown in the compact notch on the hosting display. Hiding a plugin lets the
  /// next activity take its slot.
  public var visibleActivities: [PublishedActivity] {
    Array(rankedActivities.prefix(settings.values.visibleActivityLimit))
  }

  /// Audio level channel IDs currently rendered in the compact notch wings.
  ///
  /// Matches `CompactNotchView` slot rules (slot 0, or slot 1 when `others.count == 1`) and returns
  /// empty whenever expanded, in Command Palette mode, asleep, screen-locked, under Reduce Motion,
  /// or when the compact notch is hidden.
  public var visibleCompactAudioVisualizerChannels: Set<ContributionID> {
    guard
      host.mode == .compact,
      geometry != nil,
      !audioChannels.isDisplaySleeping,
      !audioChannels.isScreenLocked,
      !audioChannels.isReduceMotionEnabled
    else {
      return []
    }
    let visible = visibleActivities
    guard !visible.isEmpty else { return [] }
    let othersCount = visible.count - 1
    var channels = Set<ContributionID>()
    for (index, item) in visible.enumerated() {
      guard index == 0 || othersCount == 1 else { continue }
      if case .audioVisualizer(let spec) = item.activity.content,
        case .live(let channelKey) = spec.source
      {
        channels.insert(ContributionID(plugin: item.id.plugin, key: channelKey))
      }
    }
    return channels
  }

  /// Reconciles registered audio level channels with ``visibleCompactAudioVisualizerChannels``.
  public func syncAudioVisualizerVisibility() {
    audioChannels.updateVisibility(visibleCompactAudioVisualizerChannels)
  }

  /// Commands matching `query` whose plugins are hidden neither on the hosting display nor by the
  /// Focus filter.
  public func searchCommands(_ query: String) -> [RegisteredCommand] {
    let hiddenOnDisplay = Set(hostSettings.hiddenPlugins.map(PluginID.init(rawValue:)))
    let hiddenByFocus = activities.focusPolicy.hiddenPlugins(among: focusSelectablePlugins)
    return commands.search(query, excludingPlugins: hiddenOnDisplay.union(hiddenByFocus))
  }

  /// Tabs shown in the expanded notch, preserving registration order and merging visible plugins
  /// that share a non-nil ``PluginTabGroup/id`` at the first visible member's position.
  public var visibleTabs: [NotchTab] {
    var tabs: [NotchTab] = []
    var groupIndexByID: [String: Int] = [:]
    for entry in visiblePluginEntries {
      if let group = entry.manifest.tabGroup {
        if let index = groupIndexByID[group.id] {
          let existing = tabs[index]
          tabs[index] = NotchTab(
            id: existing.id,
            name: existing.name,
            shortName: existing.shortName,
            systemImage: existing.systemImage,
            members: existing.members + [entry],
            showsMemberPicker: existing.showsMemberPicker
          )
        } else {
          groupIndexByID[group.id] = tabs.count
          tabs.append(
            NotchTab(
              id: group.id,
              name: group.name,
              shortName: group.shortName,
              systemImage: group.systemImage,
              members: [entry],
              showsMemberPicker: group.showsMemberPicker
            ))
        }
      } else {
        tabs.append(
          NotchTab(
            id: entry.id.rawValue,
            name: entry.manifest.name,
            shortName: entry.manifest.shortName,
            systemImage: entry.manifest.systemImage,
            members: [entry],
            showsMemberPicker: false
          ))
      }
    }
    return tabs
  }

  /// Tab in ``visibleTabs`` containing ``expandedPlugin``, or `nil` if no tabs are visible.
  public var activeTab: NotchTab? {
    guard let expandedPlugin else { return nil }
    return visibleTabs.first { $0.contains(expandedPlugin) }
  }

  /// Plugin shown in the expanded notch: the user's choice, a visible sibling in its tab group,
  /// the publisher of the top Live Activity, or the first visible active plugin.
  public var expandedPlugin: PluginID? {
    let entries = visiblePluginEntries
    let visible = entries.map(\.id)
    let topActivity = rankedActivities.first?.id.plugin
    if let selected = host.selectedPlugin {
      if visible.contains(selected) {
        return selected
      }
      if let group = focusSelectablePlugins.first(where: { $0.id == selected })?.tabGroup {
        let siblings = entries.filter { $0.manifest.tabGroup?.id == group.id }.map(\.id)
        if let topActivity, siblings.contains(topActivity) {
          return topActivity
        }
        if let firstSibling = siblings.first {
          return firstSibling
        }
      }
    }
    if let topActivity, visible.contains(topActivity) {
      return topActivity
    }
    return visible.first
  }

  /// Moves the selection by `offset` tabs and stops at either end.
  public func selectPlugin(offsetBy offset: Int) {
    let tabs = visibleTabs
    guard let expandedPlugin,
      let current = tabs.firstIndex(where: { $0.contains(expandedPlugin) })
    else { return }
    let targetTab = tabs[min(max(current + offset, 0), tabs.count - 1)]
    host.selectedPlugin = targetTab.preferredPluginID(
      selected: nil,
      topActivityPlugin: rankedActivities.first?.id.plugin
    )
  }

  // MARK: File drops

  private var lastFileDropReceiver: PluginID?

  private var fileDropRouter: FileDropRouter {
    FileDropRouter(
      candidates: visiblePlugins.compactMap { id in
        (plugins.activePlugin(id) as? any FileDropReceiver).map {
          FileDropRouter.Candidate(id: id, offer: $0.fileDropOffer)
        }
      },
      // The tab that was open when the drag began. Once the chooser is up, `expandedPlugin` is only a
      // fallback (the first tab, or the top activity's), not something the user opened.
      open: host.mode == .expanded && host.fileDropChoices.isEmpty ? expandedPlugin : nil,
      lastUsed: lastFileDropReceiver)
  }

  /// Plugin that would receive files dropped now, ignoring what kind of files they are: the one in
  /// the expanded notch if it accepts files, else the first visible active plugin that does. `nil`
  /// when there is no receiver. Which plugin takes a particular drop is `fileDragEntered`'s call.
  public var fileDropTarget: PluginID? {
    let receivers = visiblePlugins.filter { plugins.activePlugin($0) is any FileDropReceiver }
    return [expandedPlugin].compactMap(\.self).first(where: receivers.contains) ?? receivers.first
  }

  /// Expands the notch for files being dragged over it. `files` are the dragged files, or empty
  /// when they are not known. Returns `false` if the drag is not welcome.
  ///
  /// With one plugin that takes the files, the notch opens on it. With several, it opens on a
  /// chooser (`host.fileDropChoices`) and the drop goes to the tile the user drops on.
  public func fileDragEntered(_ files: [URL] = []) -> Bool {
    guard host.mode != .commandPalette else { return false }
    switch fileDropRouter.route(for: files) {
    case .refuse:
      host.fileDropChoices = []
      return false
    case .direct(let target):
      host.fileDropChoices = []
      host.expand()
      if host.selectedPlugin != target {
        host.selectedPlugin = target
      }
      return true
    case .choose(let choices):
      host.expand()
      if host.fileDropChoices != choices {
        host.fileDropChoices = choices
      }
      return true
    }
  }

  /// The drag ended without a drop on a tile, or its drop was handled.
  public func fileDragEnded() {
    host.fileDropChoices = []
  }

  /// Gives dropped files to the plugin that takes them, when only one does. While the user has to
  /// choose, use `receiveDroppedFiles(_:into:)` instead. Returns `false` if no plugin took the files.
  public func receiveDroppedFiles(_ urls: [URL]) -> Bool {
    guard
      host.mode != .commandPalette,
      !urls.isEmpty,
      host.fileDropChoices.isEmpty,
      case .direct(let target) = fileDropRouter.route(for: urls),
      let receiver = plugins.activePlugin(target) as? any FileDropReceiver
    else { return false }
    receiver.receiveDroppedFiles(urls)
    return true
  }

  /// Gives dropped files to the plugin whose tile they were dropped on. Returns `false`, and gives
  /// nothing to anyone, if that plugin is not active and visible or does not accept every file.
  public func receiveDroppedFiles(_ urls: [URL], into id: PluginID) -> Bool {
    defer { host.fileDropChoices = [] }
    guard
      host.mode == .expanded,
      visiblePlugins.contains(id),
      fileDropRouter.accepts(urls, into: id),
      let receiver = plugins.activePlugin(id) as? any FileDropReceiver
    else { return false }
    lastFileDropReceiver = id
    host.selectedPlugin = id
    receiver.receiveDroppedFiles(urls)
    return true
  }

  /// Runs the command behind the activity's button. Returns `false` if there is none any more.
  @discardableResult
  public func performAction(of item: PublishedActivity) -> Bool {
    guard
      let action = item.activity.action,
      !hostSettings.hiddenPlugins.contains(item.id.plugin.rawValue)
    else { return false }
    return commands.perform(ContributionID(plugin: item.id.plugin, key: action.commandKey))
  }

  /// Whether any visible active plugin accepts dropped files. Reads only
  /// `plugins.activeFileDropReceiverIDs`, `plugins.entries`, `activities.focusPolicy`, and
  /// `hostSettings.hiddenPlugins`, so `PresentationObserver` does not re-evaluate when the user
  /// switches tabs.
  private var hasFileDropTarget: Bool {
    let receiverIDs = plugins.activeFileDropReceiverIDs
    guard !receiverIDs.isEmpty else { return false }
    let policy = activities.focusPolicy
    let hidden = hostSettings.hiddenPlugins
    return receiverIDs.contains { id in
      guard !hidden.contains(id.rawValue), let manifest = plugins.manifest(of: id) else {
        return false
      }
      return policy.allows(manifest)
    }
  }

  /// Geometry of the display that hosts the notch, or `nil` while no display is connected or the
  /// notch is hidden on that display.
  public var geometry: NotchGeometry? {
    guard hostSettings.isNotchShown, let display = hostDisplay else { return nil }
    return NotchGeometry(display: display)
  }

  var hoverZones: HoverZones? {
    geometry?.hoverZones(hasActivities: !visibleActivities.isEmpty)
  }

  /// How the notch window must look right now, or `nil` while no display is connected or the notch
  /// is hidden on the hosting display. The theme is the hosting display's.
  public var presentation: NotchPresentation? {
    guard let geometry else { return nil }
    var values = settings.values
    values.theme = hostSettings.theme
    return NotchPresentation(
      geometry: geometry,
      mode: host.mode,
      hasActivities: !visibleActivities.isEmpty,
      hasFileDropTarget: hasFileDropTarget,
      settings: values
    )
  }
}
