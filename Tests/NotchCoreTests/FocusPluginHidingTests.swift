import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

/// CORE-10: hiding chosen plugins while a Focus is on, and getting everything back afterwards.
@MainActor
struct FocusPluginHidingTests {
  private let store: InMemoryStore
  private let hub: NotchRig
  private let probeID = ProbePlugin.manifest.id
  private let optInID = OptInPlugin.manifest.id

  init() throws {
    store = InMemoryStore()
    hub = NotchRig(store: store)
    hub.host.displays = [.macBook]
    hub.host.pointer = CGPoint(x: 700, y: 500)
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }
    try hub.plugins.register(OptInPlugin.self) { OptInPlugin() }
    hub.plugins.setEnabled(true, for: optInID)
  }

  // MARK: Policy from the Focus parameters

  @Test func policyFromParametersMapsEveryChoice() {
    let policy = FocusFilterPolicy(
      timeSensitiveOnly: true,
      context: .focus,
      hiddenCategories: [.media],
      hiddenPlugins: [probeID],
      allowedPlugins: [optInID]
    )
    #expect(
      policy
        == FocusFilterPolicy(
          minimumPriority: .timeSensitive,
          context: .focus,
          hiddenCategories: [.media],
          hiddenPlugins: [probeID],
          allowedPlugins: [optInID]
        ))
  }

  @Test func policyFromDefaultParametersIsUnrestricted() {
    // The system performs the intent with its default values when the Focus turns off.
    let defaults = FocusFilterPolicy(
      timeSensitiveOnly: false, context: nil, hiddenCategories: nil, hiddenPlugins: nil,
      allowedPlugins: nil)
    #expect(defaults == .unrestricted)
    #expect(!defaults.isRestricted)

    let empty = FocusFilterPolicy(
      timeSensitiveOnly: false, context: nil, hiddenCategories: [], hiddenPlugins: [],
      allowedPlugins: [])
    #expect(empty == .unrestricted, "an empty \"only show\" list must not hide every plugin")
  }

  @Test func hiddenPluginsAmongManifestsCoversIdentifiersCategoriesAndAllowlist() {
    let manifests = [ProbePlugin.manifest, OptInPlugin.manifest]
    let unknown = PluginID("test.not-installed")

    #expect(FocusFilterPolicy.unrestricted.hiddenPlugins(among: manifests).isEmpty)
    #expect(
      FocusFilterPolicy(hiddenPlugins: [probeID, unknown]).hiddenPlugins(among: manifests)
        == [probeID, unknown])
    #expect(
      FocusFilterPolicy(hiddenCategories: [.system]).hiddenPlugins(among: manifests)
        == [probeID, optInID])
    #expect(
      FocusFilterPolicy(allowedPlugins: [optInID]).hiddenPlugins(among: manifests) == [probeID])
  }

  // MARK: Catalog behind the plugin picker

  @Test func catalogResolvesUnknownIdentifiersInsteadOfDroppingThem() {
    let manifests = [ProbePlugin.manifest, OptInPlugin.manifest]
    let resolved = FocusPluginCatalog.descriptors(
      for: ["test.probe", "test.gone", "test.probe"], among: manifests)

    #expect(resolved.map(\.id) == ["test.probe", "test.gone"])
    #expect(resolved[0].name == "Probe")
    #expect(resolved[1].name == "test.gone")
    #expect(resolved[1].systemImage == FocusPluginCatalog.unknownSystemImage)
  }

  @Test func catalogSuggestsEveryPluginOnceInGivenOrder() {
    let manifests = [ProbePlugin.manifest, OptInPlugin.manifest, ProbePlugin.manifest]
    #expect(
      FocusPluginCatalog.suggestions(from: manifests).map(\.id) == ["test.probe", "test.opt-in"])
    #expect(FocusPluginCatalog.suggestions(from: []).isEmpty)
  }

  @Test func hubOffersDisabledBuiltInPluginsToo() {
    hub.plugins.setEnabled(false, for: optInID)
    #expect(hub.focusSelectablePlugins.map(\.id) == [probeID, optInID])
  }

  // MARK: Hiding and restoring in the hub

  @Test func hiddenPluginLosesTabCommandsAndNonCriticalActivities() {
    hub.commands.setCommands([Self.command("go")], from: probeID)
    hub.commands.setCommands([Self.command("go")], from: optInID)
    hub.activities.publish(.stub("note"), from: probeID, category: .system)
    hub.activities.publish(.stub("other"), from: optInID, category: .system)

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [probeID])

    #expect(hub.visiblePlugins == [optInID])
    #expect(hub.searchCommands("").map(\.id.plugin) == [optInID])
    #expect(hub.rankedActivities.map(\.id.plugin) == [optInID])
    #expect(hub.visibleActivities.map(\.id.plugin) == [optInID])
  }

  @Test func hidingChangesNoSettingAndDisablesNoPlugin() {
    let overrides = hub.settings.values.pluginOverrides
    let storage = store.storage
    let states = hub.plugins.entries.map(\.state)

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [probeID, optInID])
    #expect(hub.visiblePlugins.isEmpty)
    #expect(hub.plugins.entries.map(\.state) == states, "hidden is not disabled")

    hub.focusPolicy = .unrestricted
    #expect(hub.settings.values.pluginOverrides == overrides)
    #expect(store.storage == storage)
    #expect(hub.plugins.entries.map(\.state) == states)
  }

  @Test func everythingComesBackWhenTheFocusEnds() {
    hub.commands.setCommands([Self.command("go")], from: probeID)
    hub.activities.publish(.stub("note"), from: probeID, category: .system)
    hub.host.selectedPlugin = probeID
    let tabs = hub.visiblePlugins
    let commands = hub.searchCommands("").map(\.id)
    let activities = hub.rankedActivities.map(\.id)

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [probeID])
    #expect(hub.expandedPlugin == optInID)

    hub.focusPolicy = .unrestricted
    #expect(hub.visiblePlugins == tabs)
    #expect(hub.searchCommands("").map(\.id) == commands)
    #expect(hub.rankedActivities.map(\.id) == activities)
    #expect(hub.host.selectedPlugin == probeID, "the tab the user had open comes back")
    #expect(hub.expandedPlugin == probeID)
  }

  @Test func focusAndPerDisplayHidingAddUpWithoutOverwritingEachOther() throws {
    hub.commands.setCommands([Self.command("go")], from: probeID)
    hub.commands.setCommands([Self.command("go")], from: optInID)
    let displayID = try #require(hub.hostDisplay?.stableID)
    hub.settings.values.displayConfigurations[displayID] = DisplayConfiguration(
      hiddenPlugins: [optInID.rawValue])
    let configurations = hub.settings.values.displayConfigurations
    #expect(hub.searchCommands("").map(\.id.plugin) == [probeID])

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [probeID])
    #expect(hub.searchCommands("").isEmpty)
    #expect(hub.visiblePlugins.isEmpty)

    hub.focusPolicy = .unrestricted
    #expect(hub.settings.values.displayConfigurations == configurations)
    #expect(hub.searchCommands("").map(\.id.plugin) == [probeID])
    #expect(hub.visiblePlugins == [probeID])
  }

  @Test func criticalActivityOfHiddenPluginStillShowsAndItsButtonWorks() throws {
    var ran = 0
    var activity = LiveActivity.stub("alarm", priority: .critical)
    activity.action = .init(title: "Stop", commandKey: "stop")
    hub.commands.setCommands(
      [PluginCommand(key: "stop", title: "Stop", systemImage: "ant") { ran += 1 }], from: probeID)
    hub.activities.publish(activity, from: probeID, category: .system)

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [probeID])
    let item = try #require(hub.rankedActivities.first)
    #expect(item.id.key == "alarm")
    #expect(hub.performAction(of: item))
    #expect(ran == 1)
    #expect(hub.searchCommands("").isEmpty, "the palette still hides the plugin's commands")
    #expect(hub.expandedPlugin == optInID, "its tab stays hidden")
  }

  private static func command(_ key: String) -> PluginCommand {
    PluginCommand(key: key, title: "Command \(key)", systemImage: "ant") {}
  }
}
