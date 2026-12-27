import AppIntents
import AppKit
import NotchCore
import PluginMediaCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let hub: NotchHub
  let updater: SparkleUpdateController
  /// Shared by the media plugins, so that one Now Playing card can switch between players.
  private let media = MediaCoordinator()
  private lazy var windowController = NotchWindowController(hub: hub)

  override init() {
    let store = UserDefaultsStore()
    let externalPluginsURL = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first?.appending(path: "NotchHub/ExternalPlugins", directoryHint: .isDirectory)
    hub = NotchHub(
      store: store,
      launchAtLogin: SystemLaunchAtLoginService(),
      globalShortcutRegistrar: CarbonGlobalShortcutRegistrar(),
      externalPluginsDirectory: externalPluginsURL,
      externalPluginProcessHost: ExternalPluginProcessRunner()
    )
    updater = SparkleUpdateController(preferences: UpdatePreferences(store: store))
    super.init()
    let hub = hub
    let activities = hub.activities
    AppDependencyManager.shared.add(dependency: hub)
    AppDependencyManager.shared.add(dependency: activities)
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    registerPlugins()
    hub.externalPlugins.startTrustedPlugins()
    hub.globalShortcut.setTriggerHandler { [weak self] in
      self?.toggleCommandPalette()
    }
    hub.globalShortcut.reconcile()
    windowController.show()
    Task { await restoreFocusFilter() }
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    hub.launchAtLogin.refresh()
  }

  func applicationWillTerminate(_ notification: Notification) {
    hub.globalShortcut.shutDown()
    hub.externalPlugins.shutDown()
    hub.plugins.shutDown()
    windowController.close()
  }

  func openCommandPalette() {
    windowController.openCommandPalette()
  }

  func toggleCommandPalette() {
    windowController.toggleCommandPalette()
  }

  private func registerPlugins() {
    do {
      try BuiltInPlugins(hub: hub, media: media).registerAll()
    } catch {
      assertionFailure("Built-in plugins must have unique identifiers: \(error)")
    }
  }

  /// Applies the filter of a Focus that was already on when the app launched.
  private func restoreFocusFilter() async {
    // Throws when no Focus with a Notch Hub filter is active, which needs no handling.
    hub.focusPolicy = (try? await NotchFocusFilterIntent.current)?.policy ?? .unrestricted
  }
}
