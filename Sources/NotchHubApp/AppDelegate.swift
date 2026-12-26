import AppIntents
import AppKit
import DevHubCore
import NotchCore
import PluginAIAgents
import PluginAIQuota
import PluginAppleMusic
import PluginAudioOutput
import PluginAudioWaveform
import PluginBattery
import PluginBluetoothBattery
import PluginCalendar
import PluginCameraMirror
import PluginClipboardOCR
import PluginFileShelf
import PluginGitPRMonitor
import PluginHardwareAlerts
import PluginJira
import PluginKeepAwake
import PluginLyrics
import PluginMediaCore
import PluginMicMute
import PluginSpotify
import PluginSystemHUD
import PluginSystemMonitor
import PluginTimers
import PluginWorktreeOpenSpec
import PluginYouTubeMusic

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let hub: NotchHub
  let updater: SparkleUpdateController
  /// Shared by the media plugins, so that one Now Playing card can switch between players.
  private let media = MediaCoordinator()
  private lazy var windowController = NotchWindowController(hub: hub)

  override init() {
    let store = UserDefaultsStore()
    hub = NotchHub(store: store, launchAtLogin: SystemLaunchAtLoginService())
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
    windowController.show()
    Task { await restoreFocusFilter() }
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    hub.launchAtLogin.refresh()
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
      try hub.plugins.register(ClipboardOCRPlugin.self) { ClipboardOCRPlugin() }
      try hub.plugins.register(CameraMirrorPlugin.self) { CameraMirrorPlugin() }
      try hub.plugins.register(MicMutePlugin.self) { MicMutePlugin() }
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
      try hub.plugins.register(LyricsPlugin.self) { [media] in LyricsPlugin(media: media) }
      try hub.plugins.register(JiraPlugin.self) { JiraPlugin(hub: devHub) }
      try hub.plugins.register(WorktreeOpenSpecPlugin.self) { WorktreeOpenSpecPlugin(hub: devHub) }
      try hub.plugins.register(AIAgentsPlugin.self) { AIAgentsPlugin(hub: devHub) }
      try hub.plugins.register(GitPRMonitorPlugin.self) { GitPRMonitorPlugin() }
      try hub.plugins.register(SystemHUDPlugin.self) { SystemHUDPlugin() }
      try hub.plugins.register(KeepAwakePlugin.self) { KeepAwakePlugin() }
      try hub.plugins.register(BatteryPlugin.self) { BatteryPlugin() }
      try hub.plugins.register(BluetoothBatteryPlugin.self) { BluetoothBatteryPlugin() }
      try hub.plugins.register(AIQuotaPlugin.self) { AIQuotaPlugin() }
      try hub.plugins.register(SystemMonitorPlugin.self) { SystemMonitorPlugin() }
      try hub.plugins.register(HardwareAlertsPlugin.self) { HardwareAlertsPlugin() }
      try hub.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin() }
      try hub.plugins.register(AudioWaveformPlugin.self) { [media] in
        AudioWaveformPlugin(media: media)
      }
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
