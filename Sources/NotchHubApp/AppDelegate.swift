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
  private lazy var onboardingWindow = OnboardingWindowController(hub: hub)
  private lazy var settingsWindow = SettingsWindowController(hub: hub) { [updater] in
    UpdatesSettingsView(updater: updater)
  }

  override init() {
    let store = UserDefaultsStore()
    let externalPluginsURL = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first?.appending(path: "NotchHub/ExternalPlugins", directoryHint: .isDirectory)
    hub = NotchHub(
      store: store,
      launchAtLogin: SystemLaunchAtLoginService(),
      globalShortcutRegistrar: CarbonGlobalHotkeyRegistrar(),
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
    // A new user chooses their plugins first, so none starts that they are about to switch off.
    let showsOnboarding = hub.settings.needsOnboarding
    if showsOnboarding {
      hub.plugins.deferActivation()
    }
    registerPlugins()
    hub.onboardingPresenter = { [weak self] in self?.onboardingWindow.present() }
    hub.settingsPresenter = { [weak self] in self?.openSettings() }
    if showsOnboarding {
      onboardingWindow.present()
    }
    hub.externalPlugins.startTrustedPlugins()
    hub.globalShortcut.setTriggerHandler { [weak self] in
      self?.toggleCommandPalette()
    }
    windowController.show()
    hub.globalShortcut.reconcile()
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

  func openSettings() {
    settingsWindow.present()
  }

  func toggleCommandPalette() {
    windowController.toggleCommandPalette()
  }

  private func registerPlugins() {
    do {
      hub.onboardingGroups = try BuiltInPlugins(hub: hub, media: media).registerAll()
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
