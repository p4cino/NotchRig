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

/// The built-in plugins, in the order of their tabs. The only place that knows which exist.
///
/// A new plugin goes at the end of the group of its kind, so that two plugins of different kinds
/// never touch the same lines. Its module needs no entry in `Package.swift`; see there.
@MainActor
struct BuiltInPlugins {
  let hub: NotchHub
  /// Shared by the media plugins, so that one Now Playing card can switch between players.
  let media: MediaCoordinator
  /// Shared by the Dev Hub plugins.
  private let devHub = DevHub()

  init(hub: NotchHub, media: MediaCoordinator) {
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
        dispatcher: Self.makeVoiceDispatcher(hub: hub),
        agentHandoff: { DevHubVoiceAgentHandoff(hub: devHub) })
    }
    try hub.plugins.register(CloudUploadPlugin.self) { CloudUploadPlugin() }
    try hub.plugins.register(ColorPickerQRPlugin.self) { ColorPickerQRPlugin() }
    try hub.plugins.register(TranslatePlugin.self) { TranslatePlugin() }
    try hub.plugins.register(ShortcutsPlugin.self) { ShortcutsPlugin() }
    try hub.plugins.register(LANSharePlugin.self) { LANSharePlugin() }
    try hub.plugins.register(TeleprompterPlugin.self) { TeleprompterPlugin() }
    try hub.plugins.register(NotificationsPlugin.self) { NotificationsPlugin() }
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

  private static func makeVoiceDispatcher(hub: NotchHub) -> VoicePluginDispatcher {
    VoicePluginDispatcher(
      addTask: { [weak hub] title, scheduledOn in
        guard
          let hub,
          let capture = hub.plugins.activePlugin(TasksPlannerPlugin.manifest.id)
            as? any TaskCapture
        else {
          return .unavailable(pluginName: TasksPlannerPlugin.manifest.name)
        }
        do {
          try capture.addTask(title: title, scheduledOn: scheduledOn)
          return .performed
        } catch {
          return .failed("Could not add task (\(error)).")
        }
      },
      addNote: { [weak hub] text in
        guard
          let hub,
          let capture = hub.plugins.activePlugin(TasksPlannerPlugin.manifest.id)
            as? any TaskCapture
        else {
          return .unavailable(pluginName: TasksPlannerPlugin.manifest.name)
        }
        do {
          try capture.addNote(text: text)
          return .performed
        } catch {
          return .failed("Could not save note (\(error)).")
        }
      },
      startTimer: { [weak hub] kind in
        guard let hub else { return .unavailable(pluginName: TimersPlugin.manifest.name) }
        let key = kind == .pomodoro ? "pomodoro.start" : "focus.start"
        let performed = hub.commands.perform(
          ContributionID(plugin: TimersPlugin.manifest.id, key: key))
        return performed ? .performed : .unavailable(pluginName: TimersPlugin.manifest.name)
      },
      saveBookmark: { [weak hub] in
        guard let hub else { return .unavailable(pluginName: BookmarksPlugin.manifest.name) }
        let performed = hub.commands.perform(
          ContributionID(
            plugin: BookmarksPlugin.manifest.id,
            key: BookmarksPlugin.CommandKey.saveCurrentTab
          ))
        return performed ? .performed : .unavailable(pluginName: BookmarksPlugin.manifest.name)
      },
      keepAwake: { [weak hub] action in
        guard let hub else { return .unavailable(pluginName: KeepAwakePlugin.manifest.name) }
        guard hub.plugins.activePlugin(KeepAwakePlugin.manifest.id) != nil else {
          return .unavailable(pluginName: KeepAwakePlugin.manifest.name)
        }
        let key =
          switch action {
          case .toggle: "keepawake.toggle"
          case .stop: "keepawake.stop"
          case .fifteenMinutes: "keepawake.start.15m"
          case .thirtyMinutes: "keepawake.start.30m"
          case .oneHour: "keepawake.start.1h"
          case .indefinite: "keepawake.start.indefinite"
          }
        let performed = hub.commands.perform(
          ContributionID(plugin: KeepAwakePlugin.manifest.id, key: key))
        if !performed, action == .stop {
          return .failed("Keep Awake is not currently active.")
        }
        return performed ? .performed : .unavailable(pluginName: KeepAwakePlugin.manifest.name)
      }
    )
  }

  /// Players, lyrics and audio.
  private func registerMedia() throws {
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
    try hub.plugins.register(AudioOutputPlugin.self) { AudioOutputPlugin() }
    try hub.plugins.register(AudioWaveformPlugin.self) { [media] in
      AudioWaveformPlugin(media: media)
    }
    try hub.plugins.register(PerAppAudioPlugin.self) { PerAppAudioPlugin() }
    try hub.plugins.register(EqualizerPlugin.self) { [media] in EqualizerPlugin(media: media) }
  }

  /// Jira, worktrees, agents, pull requests and AI usage.
  private func registerDeveloper() throws {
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
