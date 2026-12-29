import Foundation
import NotchPluginSDK
import Testing

@testable import NotchCore

@MainActor
struct NotchHostTests {
  private let store: InMemoryStore
  private let hub: NotchHub

  init() {
    store = InMemoryStore()
    hub = NotchHub(store: store)
    hub.host.displays = [.macBook, .external]
    hub.host.pointer = CGPoint(x: 700, y: 500)
  }

  @Test func hoverExpandsAndCollapses() {
    hub.host.expand()
    #expect(hub.host.mode == .expanded)
    hub.host.pointerExited()
    #expect(hub.host.mode == .compact)
  }

  @Test func commandPaletteStaysOpenWhenPointerLeaves() {
    hub.host.openCommandPalette()
    hub.host.expand()
    hub.host.pointerExited()
    #expect(hub.host.mode == .commandPalette)
    hub.host.collapse()
    #expect(hub.host.mode == .compact)
  }

  @Test func commandPaletteFromExpandedDismissesBackToExpandedAndPreservesSelection() throws {
    try registerTwoPlugins()
    hub.host.selectedPlugin = OptInPlugin.manifest.id
    hub.host.expand()
    #expect(hub.host.mode == .expanded)

    hub.host.openCommandPalette()
    #expect(hub.host.mode == .commandPalette)
    #expect(hub.host.openedCommandPaletteFromExpanded)
    #expect(hub.host.selectedPlugin == OptInPlugin.manifest.id)

    hub.host.dismissCommandPalette()
    #expect(hub.host.mode == .expanded)
    #expect(!hub.host.openedCommandPaletteFromExpanded)
    #expect(hub.host.selectedPlugin == OptInPlugin.manifest.id)
  }

  @Test func commandPaletteFromCompactDismissesBackToCompactAndPreservesSelection() throws {
    try registerTwoPlugins()
    hub.host.selectedPlugin = OptInPlugin.manifest.id
    #expect(hub.host.mode == .compact)

    hub.host.openCommandPalette()
    #expect(hub.host.mode == .commandPalette)
    #expect(!hub.host.openedCommandPaletteFromExpanded)
    #expect(hub.host.selectedPlugin == OptInPlugin.manifest.id)

    hub.host.dismissCommandPalette()
    #expect(hub.host.mode == .compact)
    #expect(!hub.host.openedCommandPaletteFromExpanded)
    #expect(hub.host.selectedPlugin == OptInPlugin.manifest.id)
  }

  @Test func collapseFromCommandPaletteAlwaysCollapsesAndResetsOrigin() throws {
    try registerTwoPlugins()
    hub.host.selectedPlugin = OptInPlugin.manifest.id
    hub.host.expand()
    hub.host.openCommandPalette()
    #expect(hub.host.openedCommandPaletteFromExpanded)

    hub.host.collapse()
    #expect(hub.host.mode == .compact)
    #expect(!hub.host.openedCommandPaletteFromExpanded)
    #expect(hub.host.selectedPlugin == OptInPlugin.manifest.id)
  }

  @Test func onlyCommandPaletteTakesKeyboard() {
    #expect(hub.presentation?.acceptsKeyboard == false)
    hub.host.expand()
    #expect(hub.presentation?.acceptsKeyboard == false)
    hub.host.openCommandPalette()
    #expect(hub.presentation?.acceptsKeyboard == true)
  }

  @Test func compactNotchIsBlackInEveryTheme() {
    #expect(hub.presentation?.surface == .black)
    hub.host.expand()
    #expect(hub.presentation?.surface == .glass)
    hub.settings.values.theme = .classicBlack
    #expect(hub.presentation?.surface == .black)
  }

  @Test func pillUsesThemeAndRoundsAllCorners() throws {
    hub.host.pointer = CGPoint(x: -100, y: 500)
    let presentation = try #require(hub.presentation)

    #expect(presentation.surface == .glass)
    #expect(presentation.roundsTopCorners)
    #expect(presentation.cornerRadius == presentation.frame.height / 2)
  }

  @Test func idleNotchShowsNothingAroundCameraHousing() throws {
    let idle = try #require(hub.presentation)
    #expect(idle.earRadius == 0)
    #expect(!idle.hasHighlight)
    #expect(idle.opaqueHeight == 32)

    hub.host.expand()
    let expanded = try #require(hub.presentation)
    #expect(expanded.earRadius > 0)
    #expect(expanded.hasHighlight)
  }

  @Test func manifestShortNameDefaultsToNameAndHonorsOverride() {
    let defaultName = PluginManifest(
      id: PluginID("test.default"), name: "Calendar", summary: "", category: .productivity,
      systemImage: "calendar")
    #expect(defaultName.shortName == "Calendar")

    let customName = PluginManifest(
      id: PluginID("test.custom"), name: "File Shelf", shortName: "Shelf", summary: "",
      category: .productivity, systemImage: "tray.full")
    #expect(customName.shortName == "Shelf")
  }

  @Test func changingDisplayPolicyMovesNotchImmediately() {
    hub.host.pointer = CGPoint(x: -100, y: 500)
    #expect(hub.geometry?.display.id == 2)
    hub.settings.values.displayPolicy = .builtInDisplay
    #expect(hub.geometry?.display.id == 1)
  }

  @Test func pinnedDisplayTracksScreenAndFallsBackWhenDisconnected() {
    let laptop = DisplayMetrics(
      id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
      auxiliaryLeftWidth: 663, auxiliaryRightWidth: 664, menuBarHeight: 33, isBuiltIn: true,
      stableID: "UUID-BUILTIN", name: "Built-in"
    )
    let studio = DisplayMetrics(
      id: 2, frame: CGRect(x: -2560, y: 200, width: 2560, height: 1440), menuBarHeight: 30,
      stableID: "UUID-STUDIO", name: "Studio Display"
    )
    hub.host.displays = [laptop, studio]
    hub.host.pointer = CGPoint(x: 700, y: 500)

    hub.settings.values.displayPolicy = .pinned("UUID-STUDIO")
    #expect(hub.geometry?.display.stableID == "UUID-STUDIO")

    hub.host.displays = [laptop]
    #expect(hub.geometry?.display.stableID == "UUID-BUILTIN")

    hub.host.displays = [laptop, studio]
    #expect(hub.geometry?.display.stableID == "UUID-STUDIO")
  }

  @Test func focusFilterHidesAndRestoresPluginsWithoutPersistingOverrides() throws {
    try registerTwoPlugins()
    let probeID = ProbePlugin.manifest.id
    let optInID = OptInPlugin.manifest.id
    let overridesBefore = hub.settings.values.pluginOverrides
    let storageBefore = store.storage

    hub.host.expand()
    #expect(hub.visiblePlugins == [probeID, optInID])
    #expect(hub.expandedPlugin == probeID)

    hub.focusPolicy = FocusFilterPolicy(hiddenPlugins: [probeID])
    #expect(hub.visiblePlugins == [optInID])
    #expect(hub.visiblePluginEntries.map(\.id) == [optInID])
    #expect(hub.expandedPlugin == optInID)
    #expect(hub.plugins.entries.filter { $0.state == .active }.count == 2)
    #expect(hub.settings.values.pluginOverrides == overridesBefore)
    #expect(store.storage == storageBefore)

    // Selection cannot move to a plugin hidden by the Focus filter.
    hub.selectPlugin(offsetBy: -1)
    #expect(hub.expandedPlugin == optInID)

    // Hiding all plugins clears expandedPlugin while keeping plugins active in the registry.
    hub.focusPolicy = FocusFilterPolicy(hiddenCategories: [.system])
    #expect(hub.visiblePlugins.isEmpty)
    #expect(hub.expandedPlugin == nil)
    #expect(hub.plugins.entries.filter { $0.state == .active }.count == 2)

    // Turning the Focus filter off cleanly restores visibility.
    hub.focusPolicy = .unrestricted
    #expect(hub.visiblePlugins == [probeID, optInID])
    #expect(hub.plugins.entries.filter { $0.state == .active }.count == 2)
    #expect(hub.settings.values.pluginOverrides == overridesBefore)
    #expect(store.storage == storageBefore)
  }

  @Test func observerReactsToFocusFilterHidingActivity() async throws {
    var widths: [CGFloat?] = []
    let observer = PresentationObserver(hub: hub) {
      widths.append($0?.frame.width)
    }
    #expect(widths == [185])

    let media = PluginID("test.media")
    hub.activities.publish(.stub("song"), from: media, category: .media)
    await settle()
    #expect(widths == [185, 377])

    hub.focusPolicy = FocusFilterPolicy(hiddenCategories: [.media])
    await settle()
    #expect(widths == [185, 377, 185])

    hub.focusPolicy = .unrestricted
    await settle()
    #expect(widths == [185, 377, 185, 377])
    withExtendedLifetime(observer) {}
  }

  @Test func expandedNotchOpensOnPluginWithTopActivity() throws {
    try registerTwoPlugins()
    #expect(hub.expandedPlugin == ProbePlugin.manifest.id)

    hub.activities.publish(.stub("call", priority: .critical), from: OptInPlugin.manifest.id)
    #expect(hub.expandedPlugin == OptInPlugin.manifest.id)
  }

  @Test func userChoiceOfTabPersistsAcrossCollapse() throws {
    try registerTwoPlugins()
    #expect(hub.host.selectedPlugin == nil)
    hub.activities.publish(.stub("song", priority: .standard), from: ProbePlugin.manifest.id)
    #expect(hub.expandedPlugin == ProbePlugin.manifest.id)

    hub.host.expand()
    hub.selectPlugin(offsetBy: 1)
    #expect(hub.expandedPlugin == OptInPlugin.manifest.id)
    hub.selectPlugin(offsetBy: 1)
    #expect(hub.expandedPlugin == OptInPlugin.manifest.id)

    hub.host.pointerExited()
    #expect(hub.host.mode == .compact)
    #expect(hub.host.selectedPlugin == OptInPlugin.manifest.id)
    hub.host.expand()
    #expect(hub.expandedPlugin == OptInPlugin.manifest.id)

    hub.activities.publish(.stub("track", priority: .ambient), from: ProbePlugin.manifest.id)
    hub.host.collapse()
    #expect(hub.host.mode == .compact)
    hub.host.expand()
    #expect(hub.expandedPlugin == OptInPlugin.manifest.id)
  }

  @Test func selectionLeavesPluginThatWasDisabled() throws {
    try registerTwoPlugins()
    hub.host.selectedPlugin = ProbePlugin.manifest.id
    hub.plugins.setEnabled(false, for: ProbePlugin.manifest.id)
    #expect(hub.expandedPlugin == OptInPlugin.manifest.id)

    hub.plugins.setEnabled(false, for: OptInPlugin.manifest.id)
    #expect(hub.expandedPlugin == nil)
    hub.selectPlugin(offsetBy: 1)
    #expect(hub.host.selectedPlugin == ProbePlugin.manifest.id)
  }

  @Test func activityButtonRunsCommandOfItsPlugin() throws {
    var ran: [String] = []
    var activity = LiveActivity.stub("event")
    activity.action = .init(title: "Join", commandKey: "join")
    let id = PluginID("test.calendar")
    hub.activities.publish(activity, from: id)
    for plugin in [id, PluginID("test.other")] {
      hub.commands.setCommands(
        [
          PluginCommand(key: "join", title: "Join", systemImage: "ant") {
            ran.append(plugin.rawValue)
          }
        ], from: plugin)
    }
    let item = try #require(hub.activities.ranked.first)

    #expect(hub.performAction(of: item))
    #expect(ran == [id.rawValue])

    hub.commands.removeAll(from: id)
    #expect(!hub.performAction(of: item))
    #expect(ran.count == 1)
  }

  private func registerTwoPlugins() throws {
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }
    try hub.plugins.register(OptInPlugin.self) { OptInPlugin() }
    hub.plugins.setEnabled(true, for: OptInPlugin.manifest.id)
  }

  @Test func hasNoPresentationWithoutDisplays() {
    hub.host.displays = []
    #expect(hub.presentation == nil)
  }

  @Test func observerDeliversEachNestedChangeOnce() async {
    var widths: [CGFloat?] = []
    var observer: PresentationObserver? = PresentationObserver(hub: hub) {
      widths.append($0?.frame.width)
    }
    #expect(widths == [185])

    hub.activities.publish(.stub("song"), from: PluginID("test.media"))
    hub.activities.publish(.stub("event"), from: PluginID("test.calendar"))
    await settle()
    #expect(widths == [185, 377])

    hub.host.pointer.x += 1
    await settle()
    #expect(widths == [185, 377], "an unchanged presentation must not be delivered again")

    hub.host.displays = []
    await settle()
    #expect(widths == [185, 377, nil])

    withExtendedLifetime(observer) {}
    observer = nil
    hub.host.displays = [.macBook]
    await settle()
    #expect(widths.count == 3)
  }
}

struct SwipeRecognizerTests {
  private var recognizer = SwipeRecognizer()

  @Test mutating func firesOncePerGesture() {
    #expect(recognizer.move(deltaX: -30, deltaY: 0) == nil)
    #expect(recognizer.move(deltaX: -30, deltaY: 0) == .left)
    #expect(recognizer.move(deltaX: -300, deltaY: 0) == nil)

    recognizer.begin()
    #expect(recognizer.move(deltaX: 50, deltaY: 5) == .right)
  }

  @Test mutating func ignoresVerticalScrolling() {
    #expect(recognizer.move(deltaX: 45, deltaY: 60) == nil)
  }
}
