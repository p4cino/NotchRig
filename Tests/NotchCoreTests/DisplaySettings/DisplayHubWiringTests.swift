import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

/// Two displays side by side: the built-in laptop screen on the left and a studio display on the
/// right. Each has an explicit stable ID, so per-display configurations can be keyed by it.
enum DisplayHubDisplays {
  static let laptop = DisplayMetrics(
    id: 1,
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    safeAreaTop: 32,
    auxiliaryLeftWidth: 663,
    auxiliaryRightWidth: 664,
    menuBarHeight: 33,
    isBuiltIn: true,
    stableID: "DISPLAY-LAPTOP",
    name: "Built-in"
  )
  static let studio = DisplayMetrics(
    id: 2,
    frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
    menuBarHeight: 30,
    stableID: "DISPLAY-STUDIO",
    name: "Studio Display"
  )
  static let laptopPointer = CGPoint(x: 700, y: 500)
  static let studioPointer = CGPoint(x: 2000, y: 500)
}

@MainActor
struct DisplayHubWiringTests {
  private let store: InMemoryStore
  private let hub: NotchRig

  init() {
    store = InMemoryStore()
    hub = NotchRig(store: store)
    hub.host.displays = [DisplayHubDisplays.laptop, DisplayHubDisplays.studio]
    hub.host.pointer = DisplayHubDisplays.laptopPointer
  }

  /// Moves the pointer onto the studio display, which becomes the hosting display.
  private func moveToStudio() {
    hub.host.pointer = DisplayHubDisplays.studioPointer
  }

  private func registerTwoPlugins() throws {
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }
    try hub.plugins.register(OptInPlugin.self) { OptInPlugin() }
    hub.plugins.setEnabled(true, for: OptInPlugin.manifest.id)
  }

  @Test func withoutConfigurationEveryDisplayFollowsTheGlobalSettings() {
    #expect(hub.hostDisplay?.stableID == DisplayHubDisplays.laptop.stableID)
    #expect(hub.hostSettings == EffectiveDisplaySettings())
    #expect(hub.hoverConfiguration.opensOnHover)

    hub.settings.values.theme = .classicBlack
    hub.settings.values.triggerMode = .clickOnly
    hub.host.expand()
    #expect(hub.presentation?.surface == .black)
    #expect(hub.hostSettings.theme == .classicBlack)
    #expect(!hub.hoverConfiguration.opensOnHover)

    moveToStudio()
    #expect(hub.hostDisplay?.stableID == DisplayHubDisplays.studio.stableID)
    #expect(hub.hostSettings.theme == .classicBlack)
    #expect(hub.presentation?.surface == .black)
    #expect(hub.settings.values.displayConfigurations.isEmpty)
  }

  @Test func perDisplayThemeReachesPresentationSurface() {
    hub.settings.setConfiguration(
      DisplayConfiguration(theme: .classicBlack), forDisplay: DisplayHubDisplays.laptop.stableID)
    hub.host.expand()

    #expect(hub.presentation?.surface == .black)
    #expect(hub.settings.values.theme == .liquidGlass, "the global theme must not change")

    moveToStudio()
    #expect(hub.presentation?.surface == .glass)
  }

  @Test func hiddenNotchGivesNoPresentationOnlyOnThatDisplay() {
    hub.settings.setConfiguration(
      DisplayConfiguration(isNotchShown: false),
      forDisplay: DisplayHubDisplays.laptop.stableID)

    #expect(hub.geometry == nil)
    #expect(hub.hoverZones == nil)
    #expect(hub.presentation == nil)

    moveToStudio()
    #expect(hub.geometry?.display.stableID == DisplayHubDisplays.studio.stableID)
    #expect(hub.hoverZones != nil)
    #expect(hub.presentation != nil)
  }

  @Test func hiddenPluginHasNoTabOnlyOnThatDisplay() throws {
    try registerTwoPlugins()
    let probeID = ProbePlugin.manifest.id
    let optInID = OptInPlugin.manifest.id
    let overridesBefore = hub.settings.values.pluginOverrides
    hub.settings.setConfiguration(
      DisplayConfiguration(hiddenPlugins: [probeID.rawValue]),
      forDisplay: DisplayHubDisplays.laptop.stableID)

    #expect(hub.visiblePlugins == [optInID])
    hub.host.expand()
    #expect(hub.expandedPlugin == optInID)
    hub.selectPlugin(offsetBy: -1)
    #expect(hub.expandedPlugin == optInID)

    // The hidden plugin keeps running and its persisted override is untouched.
    #expect(hub.plugins.entries.filter { $0.state == .active }.count == 2)
    #expect(hub.settings.values.pluginOverrides == overridesBefore)

    moveToStudio()
    #expect(hub.visiblePlugins == [probeID, optInID])
  }

  @Test func triggerModeOverrideChangesHoverBehaviorOnThatDisplay() {
    hub.settings.setConfiguration(
      DisplayConfiguration(triggerMode: .clickOnly),
      forDisplay: DisplayHubDisplays.laptop.stableID)

    #expect(!hub.hoverConfiguration.opensOnHover)
    #expect(hub.settings.values.triggerMode == .hoverAndClick)

    moveToStudio()
    #expect(hub.hoverConfiguration.opensOnHover)
  }

  @Test func configurationSurvivesDisplayDisconnectAndReturn() {
    let laptopID = DisplayHubDisplays.laptop.stableID
    let configuration = DisplayConfiguration(
      isNotchShown: false, theme: .classicBlack, lastKnownName: "Built-in")
    hub.settings.setConfiguration(configuration, forDisplay: laptopID)

    hub.host.displays = [DisplayHubDisplays.studio]
    #expect(hub.hostDisplay?.stableID == DisplayHubDisplays.studio.stableID)
    #expect(hub.presentation != nil)
    #expect(hub.settings.configuration(forDisplay: laptopID) == configuration)

    // Same stable ID, different CoreGraphics ID: the configuration must still apply.
    let returned = DisplayMetrics(
      id: 9,
      frame: DisplayHubDisplays.laptop.frame,
      safeAreaTop: 32,
      auxiliaryLeftWidth: 663,
      auxiliaryRightWidth: 664,
      menuBarHeight: 33,
      isBuiltIn: true,
      stableID: laptopID,
      name: "Built-in"
    )
    hub.host.displays = [returned, DisplayHubDisplays.studio]
    #expect(hub.hostDisplay?.stableID == laptopID)
    #expect(hub.presentation == nil)
    #expect(hub.hostSettings.theme == .classicBlack)
    #expect(hub.settings.configuration(forDisplay: laptopID) == configuration)
  }
}
