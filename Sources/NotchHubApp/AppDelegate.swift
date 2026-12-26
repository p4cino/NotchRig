import AppIntents
import AppKit
import DevHubCore
import NotchCore
import PluginAIAgents
import PluginAppleMusic
import PluginCalendar
import PluginFileShelf
import PluginJira
import PluginMediaCore
import PluginSpotify
import PluginTimers
import PluginWorktreeOpenSpec
import PluginYouTubeMusic

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let hub = NotchHub(store: UserDefaultsStore())
  /// Shared by the media plugins, so that one Now Playing card can switch between players.
  private let media = MediaCoordinator()
  private lazy var windowController = NotchWindowController(hub: hub)

  override init() {
    super.init()
    let activities = hub.activities
    AppDependencyManager.shared.add(dependency: activities)
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    registerPlugins()
    windowController.show()
    Task { await restoreFocusFilter() }
  }

  func applicationWillTerminate(_ notification: Notification) {
    hub.plugins.shutDown()
    windowController.close()
  }

  func openCommandPalette() {
    windowController.openCommandPalette()
  }

  private func registerPlugins() {
    let devHub = DevHub()
    do {
      try hub.plugins.register(TimersPlugin.self) { TimersPlugin() }
      try hub.plugins.register(FileShelfPlugin.self) { FileShelfPlugin() }
      try hub.plugins.register(CalendarPlugin.self) { CalendarPlugin() }
      try hub.plugins.register(SpotifyPlugin.self) { [media] in SpotifyPlugin(media: media) }
      try hub.plugins.register(AppleMusicPlugin.self) { [media] in AppleMusicPlugin(media: media) }
      try hub.plugins.register(YouTubeMusicPlugin.self) { [hub, media] in
        YouTubeMusicPlugin(media: media) {
          MiniPlayerHostAppearance(
            surface: hub.settings.values.theme == .liquidGlass ? .liquidGlass : .classicBlack,
            isHiddenFromScreenCapture: hub.settings.values.isHiddenFromScreenCapture
          )
        }
      }
      try hub.plugins.register(JiraPlugin.self) { JiraPlugin(hub: devHub) }
      try hub.plugins.register(WorktreeOpenSpecPlugin.self) { WorktreeOpenSpecPlugin(hub: devHub) }
      try hub.plugins.register(AIAgentsPlugin.self) { AIAgentsPlugin(hub: devHub) }
    } catch {
      assertionFailure("Built-in plugins must have unique identifiers: \(error)")
    }
  }

  /// Applies the filter of a Focus that was already on when the app launched.
  private func restoreFocusFilter() async {
    // Throws when no Focus with a Notch Hub filter is active, which needs no handling.
    if let intent = try? await NotchFocusFilterIntent.current {
      hub.activities.focusPolicy = intent.policy
    }
  }
}
