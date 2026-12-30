import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

/// A plugin hidden on the hosting display must leave no trace there: no Live Activity, no command in
/// the palette, no expanded tab. Its activities still show on the other displays.
@MainActor
struct DisplayHiddenPluginTests {
  private let store: InMemoryStore
  private let hub: NotchRig
  private let hiddenID = ProbePlugin.manifest.id
  private let shownID = OptInPlugin.manifest.id

  init() {
    store = InMemoryStore()
    hub = NotchRig(store: store)
    hub.host.displays = [DisplayHubDisplays.laptop, DisplayHubDisplays.studio]
    hub.host.pointer = DisplayHubDisplays.laptopPointer
    hub.settings.values.visibleActivityLimit = 1
  }

  /// Hides the probe plugin on the laptop display only, which is the hosting display at first.
  private func hideProbeOnLaptop() {
    hub.settings.setConfiguration(
      DisplayConfiguration(hiddenPlugins: [hiddenID.rawValue]),
      forDisplay: DisplayHubDisplays.laptop.stableID)
  }

  private func moveToStudio() {
    hub.host.pointer = DisplayHubDisplays.studioPointer
  }

  private func registerTwoPlugins() throws {
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }
    try hub.plugins.register(OptInPlugin.self) { OptInPlugin() }
    hub.plugins.setEnabled(true, for: shownID)
  }

  @Test func hiddenPluginActivityIsAbsentOnlyOnThatDisplayAndNextOneFillsTheSlot() {
    hub.activities.publish(.stub("hidden", priority: .critical), from: hiddenID)
    hub.activities.publish(.stub("shown"), from: shownID)
    hideProbeOnLaptop()

    #expect(hub.rankedActivities.map(\.id.key) == ["shown"])
    #expect(hub.visibleActivities.map(\.id.key) == ["shown"])
    #expect(hub.activities.visible.map(\.id.key) == ["hidden"], "the coordinator is unchanged")

    moveToStudio()
    #expect(hub.rankedActivities.map(\.id.key) == ["hidden", "shown"])
    #expect(hub.visibleActivities.map(\.id.key) == ["hidden"])
  }

  @Test func hiddenPluginActivityDoesNotCountAsPresentActivity() {
    hub.activities.publish(.stub("hidden", priority: .critical), from: hiddenID)
    hideProbeOnLaptop()

    #expect(hub.visibleActivities.isEmpty)
    #expect(hub.hoverZones == hub.geometry?.hoverZones(hasActivities: false))
  }

  @Test func expandedPluginIgnoresActivityOfHiddenPublisher() throws {
    try registerTwoPlugins()
    hub.activities.publish(.stub("hidden", priority: .critical), from: hiddenID)
    hub.activities.publish(.stub("shown"), from: shownID)
    hideProbeOnLaptop()
    hub.host.expand()

    #expect(hub.expandedPlugin == shownID)
    #expect(hub.expandedPlugin != hiddenID)
  }

  @Test func paletteSearchExcludesCommandsOfHiddenPlugin() throws {
    try registerTwoPlugins()
    hub.commands.setCommands(
      [PluginCommand(key: "start", title: "Start Timer", systemImage: "ant") {}],
      from: hiddenID)
    hub.commands.setCommands(
      [PluginCommand(key: "start", title: "Start Stopwatch", systemImage: "ant") {}],
      from: shownID)
    hideProbeOnLaptop()

    #expect(hub.searchCommands("start").map(\.command.title) == ["Start Stopwatch"])
    #expect(hub.searchCommands("").map(\.command.title) == ["Start Stopwatch"])

    moveToStudio()
    #expect(hub.searchCommands("start").map(\.command.title) == ["Start Stopwatch", "Start Timer"])
  }

  @Test func registryExcludingPluginsKeepsDefaultSearchUnchanged() {
    let registry = CommandPaletteRegistry()
    registry.setCommands(
      [PluginCommand(key: "a", title: "Alpha", systemImage: "ant") {}], from: hiddenID)
    registry.setCommands(
      [PluginCommand(key: "b", title: "Beta", systemImage: "ant") {}], from: shownID)

    #expect(registry.search("").count == 2)
    #expect(registry.search("", excludingPlugins: [hiddenID]).map(\.command.title) == ["Beta"])
  }

  @Test func performActionRefusesActivityOfHiddenPlugin() throws {
    var ran = 0
    var activity = LiveActivity.stub("call", priority: .critical)
    activity.action = .init(title: "Join", commandKey: "join")
    hub.commands.setCommands(
      [PluginCommand(key: "join", title: "Join", systemImage: "ant") { ran += 1 }],
      from: hiddenID)
    hub.activities.publish(activity, from: hiddenID)
    let item = try #require(hub.activities.ranked.first)
    hideProbeOnLaptop()

    #expect(!hub.performAction(of: item))
    #expect(ran == 0)

    moveToStudio()
    #expect(hub.performAction(of: item))
    #expect(ran == 1)
  }
}
