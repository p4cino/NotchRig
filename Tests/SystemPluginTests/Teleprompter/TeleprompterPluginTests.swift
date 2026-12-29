import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginTeleprompter

/// The plugin inside a real host: registration, enabling and disabling.
@MainActor
struct TeleprompterPluginTests {
  private let clock = TeleprompterTestClock()
  private let hub = NotchHub(store: InMemoryStore())
  private let panel = TeleprompterFakePanel()
  private let scripts = TeleprompterMemoryStore()
  private let id = TeleprompterPlugin.manifest.id

  init() throws {
    try hub.plugins.register(TeleprompterPlugin.self) { [clock, scripts, panel] in
      TeleprompterPlugin(clock: clock.clock, store: { scripts }, panel: { panel })
    }
    hub.plugins.setEnabled(true, for: id)
  }

  private func activeModel() throws -> TeleprompterModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? TeleprompterPlugin)
    return try #require(plugin.model)
  }

  private var commandKeys: Set<String> {
    Set(hub.commands.search("").filter { $0.id.plugin == id }.map(\.id.key))
  }

  @Test func manifestIsDisabledByDefaultNeedsNothingAndTakesNoFiles() throws {
    let manifest = TeleprompterPlugin.manifest
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .calls)
    #expect(manifest.permissions.isEmpty)
    #expect(manifest.category == .communication)
    #expect(manifest.shortName.count <= 8)
    let plugin = try #require(hub.plugins.activePlugin(id))
    #expect(!(plugin is any FileDropReceiver))
  }

  @Test func startDoesNoWorkAndPublishesNoActivity() throws {
    let model = try activeModel()
    #expect(!model.isPlaying)
    #expect(!panel.isShown)
    #expect(clock.sleeperCount == 0)
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandKeys == ["teleprompter.toggle", "teleprompter.restart", "teleprompter.panel"])
  }

  @Test func disablingStopsTheScrollingTheCommandsAndThePanel() async throws {
    let model = try activeModel()
    model.notchViewAppeared()
    model.updateLayout(contentHeight: 1200, viewportHeight: 200, on: .notch)
    model.play()
    model.showPanel()
    model.updateLayout(contentHeight: 1200, viewportHeight: 200, on: .panel)
    await settle()
    #expect(clock.sleeperCount == 1)
    #expect(panel.isShown)

    hub.plugins.setEnabled(false, for: id)
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(model.isStopped)
    #expect(!panel.isShown)
    #expect(commandKeys.isEmpty)
    await settle()
    #expect(clock.sleeperCount == 0)

    await clock.advance(by: 60)
    #expect(!model.isPlaying)
  }

  @Test func enablingAgainStartsFresh() async throws {
    let first = try activeModel()
    first.showPanel()
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)

    let second = try activeModel()
    #expect(second !== first)
    #expect(!second.isPanelOpen)
    #expect(!second.isPlaying)
    #expect(commandKeys.count == 3)
  }

  @Test func shuttingTheHostDownStopsIt() async throws {
    let model = try activeModel()
    model.showPanel()
    hub.plugins.shutDown()
    #expect(model.isStopped)
    #expect(!panel.isShown)
  }

  #if os(macOS)
    @Test func bothViewsExistOnlyWhileActive() throws {
      let plugin = try #require(hub.plugins.activePlugin(id) as? TeleprompterPlugin)
      #expect(plugin.makeExpandedView() != nil)
      #expect(plugin.makeSettingsView() != nil)
      hub.plugins.setEnabled(false, for: id)
      #expect(plugin.makeExpandedView() == nil)
    }
  #endif
}
