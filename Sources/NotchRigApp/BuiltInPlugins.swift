import DevHubCore
import NotchCore
import NotchPluginSDK
import PluginAIAgents
import PluginAIQuota
import PluginAppleMusic
import PluginAudioOutput
import PluginAudioWaveform
import PluginBattery
import PluginBluetoothBattery
import PluginBookmarks
import PluginCalendar
import PluginCameraMirror
import PluginCleaningLock
import PluginClipboardOCR
import PluginCloudUpload
import PluginColorPickerQR
import PluginDisks
import PluginDownloadsActivity
import PluginEqualizer
import PluginEyeBreak
import PluginFileConverter
import PluginFileShelf
import PluginGitPRMonitor
import PluginHardwareAlerts
import PluginJira
import PluginKeepAwake
import PluginLANShare
import PluginLauncher
import PluginLocalAPI
import PluginLyrics
import PluginMediaCore
import PluginMeetingStatus
import PluginMicMute
import PluginNotchTerminal
import PluginNotifications
import PluginPerAppAudio
import PluginQuickCalc
import PluginShortcuts
import PluginSlack
import PluginSpotify
import PluginSystemHUD
import PluginSystemMonitor
import PluginTasksPlanner
import PluginTeleprompter
import PluginTimers
import PluginTranslate
import PluginVoiceCapture
import PluginWeather
import PluginWindowSnapping
import PluginWorktreeOpenSpec
import PluginYouTubeMusic
import VoiceCaptureWiring

/// The built-in plugins, in the order of their tabs. The only place that knows which exist.
///
/// A new plugin goes at the end of the group of its kind, so that two plugins of different kinds
/// never touch the same lines. Its module needs no entry in `Package.swift`; see there.
@MainActor
struct BuiltInPlugins {
  let hub: NotchRig
  /// Shared by the media plugins, so that one Now Playing card can switch between players.
  let media: MediaCoordinator
  /// Shared by the Dev Hub plugins.
  private let devHub = DevHub()

  init(hub: NotchRig, media: MediaCoordinator) {
    self.hub = hub
    self.media = media
  }

  /// Registers every group and returns which group each plugin is in, for the onboarding.
  func registerAll() throws -> [PluginID: OnboardingGroup] {
    var groups: [PluginID: OnboardingGroup] = [:]
    func register(_ group: OnboardingGroup, _ body: () throws -> Void) throws {
      let first = hub.plugins.entries.count
      try body()
      for entry in hub.plugins.entries[first...] {
        groups[entry.id] = group
      }
    }
    try register(.everyday, registerEveryday)
    try register(.media, registerMedia)
    try register(.developer, registerDeveloper)
    try register(.system, registerSystem)
    return groups
  }

  /// Time, files, meetings, the clipboard, the call tools and the weather.
  private func registerEveryday() throws {
    try hub.plugins.register(TimersPlugin.self) { TimersPlugin() }
    try hub.plugins.register(FileShelfPlugin.self) { FileShelfPlugin() }
    try hub.plugins.register(CalendarPlugin.self) { CalendarPlugin() }
    try hub.plugins.register(ClipboardOCRPlugin.self) { [hub] in
      ClipboardOCRPlugin { hub.settings.values.isHiddenFromScreenCapture }
    }
    try hub.plugins.register(CameraMirrorPlugin.self) { CameraMirrorPlugin() }
    try hub.plugins.register(MicMutePlugin.self) { MicMutePlugin() }
    try hub.plugins.register(DownloadsActivityPlugin.self) { DownloadsActivityPlugin() }
    try hub.plugins.register(WeatherPlugin.self) { WeatherPlugin() }
    try hub.plugins.register(BookmarksPlugin.self) { BookmarksPlugin() }
    try hub.plugins.register(TasksPlannerPlugin.self) { TasksPlannerPlugin() }
    try hub.plugins.register(FileConverterPlugin.self) { FileConverterPlugin() }
    try hub.plugins.register(QuickCalcPlugin.self) { QuickCalcPlugin() }
    try hub.plugins.register(VoiceCapturePlugin.self) { [weak hub, devHub] in
      guard let hub else { return VoiceCapturePlugin(dispatcher: .unavailable) }
      return VoiceCapturePlugin(
        dispatcher: VoiceDispatcherFactory.make(hub: hub),
        agentHandoff: { DevHubVoiceAgentHandoff(hub: devHub) })
    }
    try hub.plugins.register(CloudUploadPlugin.self) { CloudUploadPlugin() }
    try hub.plugins.register(ColorPickerQRPlugin.self) { ColorPickerQRPlugin() }
    try hub.plugins.register(TranslatePlugin.self) { TranslatePlugin() }
    try hub.plugins.register(ShortcutsPlugin.self) { ShortcutsPlugin() }
    try hub.plugins.register(LANSharePlugin.self) { LANSharePlugin() }
    try hub.plugins.register(TeleprompterPlugin.self) { TeleprompterPlugin() }
    try hub.plugins.register(NotificationsPlugin.self) { [weak hub] in
      NotificationsPlugin {
        guard let hub else { return false }
        return !hub.focusPolicy.allows(NotificationsPlugin.manifest)
      }
    }
    try hub.plugins.register(LauncherPlugin.self) { LauncherPlugin() }
    try hub.plugins.register(LocalAPIPlugin.self) { LocalAPIPlugin() }
    try hub.plugins.register(MeetingStatusPlugin.self) { MeetingStatusPlugin() }
    // Slack sets a status during calls only if the user asks for it. A plugin cannot import
    // another plugin, so the call signal is read here, from Meeting Status, when it is running.
    try hub.plugins.register(SlackPlugin.self) { [weak hub] in
      SlackPlugin {
        let meeting = hub?.plugins.activePlugin(MeetingStatusPlugin.manifest.id)
        return (meeting as? any MeetingStatusProviding)?.isInCall
      }
    }
  }

  /// Players, lyrics and audio.
  private func registerMedia() throws {
    try hub.plugins.register(SpotifyPlugin.self) { [media] in SpotifyPlugin(media: media) }
    try hub.plugins.register(AppleMusicPlugin.self) { [media] in AppleMusicPlugin(media: media) }
    try hub.plugins.register(YouTubeMusicPlugin.self) { [hub, media] in
      YouTubeMusicPlugin(media: media) {
        let glass = NotchGlassStyle(darkness: hub.settings.values.glassDarkness)
        return MiniPlayerHostAppearance(
          surface: hub.settings.values.theme == .liquidGlass ? .liquidGlass : .classicBlack,
          glass: MiniPlayerHostAppearance.Glass(
            tintOpacity: glass.tintOpacity, scrimTopOpacity: glass.scrimTopOpacity,
            scrimBottomOpacity: glass.scrimBottomOpacity, edgeOpacity: glass.edgeTopOpacity),
          isHiddenFromScreenCapture: hub.settings.values.isHiddenFromScreenCapture
        )
      }
    }
    try hub.plugins.register(LyricsPlugin.self) { [hub, media] in
      LyricsPlugin(media: media) {
        let glass = NotchGlassStyle(darkness: hub.settings.values.glassDarkness)
        return LyricsHostGlass(
          tintOpacity: glass.tintOpacity, scrimTopOpacity: glass.scrimTopOpacity,
          scrimBottomOpacity: glass.scrimBottomOpacity, edgeOpacity: glass.edgeTopOpacity)
      }
    }
    try hub.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin() }
    try hub.plugins.register(AudioWaveformPlugin.self) { [media] in
      AudioWaveformPlugin(media: media)
    }
    try hub.plugins.register(PerAppAudioPlugin.self) { PerAppAudioPlugin() }
    try hub.plugins.register(EqualizerPlugin.self) { [media] in EqualizerPlugin(media: media) }
  }

  /// Jira, worktrees, agents, pull requests and AI usage.
  private func registerDeveloper() throws {
    hub.settingsNavigation.onDismiss = { [devHub] in devHub.clearPendingWorkspaceFocus() }
    try hub.plugins.register(JiraPlugin.self) { [devHub] in JiraPlugin(hub: devHub) }
    try hub.plugins.register(WorktreeOpenSpecPlugin.self) { [devHub] in
      WorktreeOpenSpecPlugin(hub: devHub)
    }
    try hub.plugins.register(AIAgentsPlugin.self) { [devHub] in AIAgentsPlugin(hub: devHub) }
    try hub.plugins.register(GitPRMonitorPlugin.self) { GitPRMonitorPlugin() }
    try hub.plugins.register(AIQuotaPlugin.self) { AIQuotaPlugin() }
    try hub.plugins.register(NotchTerminalPlugin.self) { NotchTerminalPlugin() }
  }

  /// The Mac itself: HUD, sleep, power, accessories and hardware.
  private func registerSystem() throws {
    try hub.plugins.register(SystemHUDPlugin.self) { SystemHUDPlugin() }
    try hub.plugins.register(KeepAwakePlugin.self) { KeepAwakePlugin() }
    try hub.plugins.register(BatteryPlugin.self) { BatteryPlugin() }
    try hub.plugins.register(BluetoothBatteryPlugin.self) { BluetoothBatteryPlugin() }
    try hub.plugins.register(SystemMonitorPlugin.self) { SystemMonitorPlugin() }
    try hub.plugins.register(HardwareAlertsPlugin.self) { HardwareAlertsPlugin() }
    try hub.plugins.register(CleaningLockPlugin.self) { CleaningLockPlugin() }
    try hub.plugins.register(EyeBreakPlugin.self) { EyeBreakPlugin() }
    try hub.plugins.register(WindowSnappingPlugin.self) { WindowSnappingPlugin() }
    try hub.plugins.register(DisksPlugin.self) { DisksPlugin() }
  }
}
