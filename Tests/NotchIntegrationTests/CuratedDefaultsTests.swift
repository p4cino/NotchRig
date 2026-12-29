import Foundation
import NotchPluginSDK
import NotchTestSupport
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
import Testing

@testable import NotchCore

@MainActor
struct CuratedDefaultsTests {
  /// All 48 built-in plugin manifests in `BuiltInPlugins` registration order.
  private static let allManifests: [PluginManifest] = [
    // Everyday
    TimersPlugin.manifest,
    FileShelfPlugin.manifest,
    CalendarPlugin.manifest,
    ClipboardOCRPlugin.manifest,
    CameraMirrorPlugin.manifest,
    MicMutePlugin.manifest,
    DownloadsActivityPlugin.manifest,
    WeatherPlugin.manifest,
    BookmarksPlugin.manifest,
    TasksPlannerPlugin.manifest,
    FileConverterPlugin.manifest,
    QuickCalcPlugin.manifest,
    VoiceCapturePlugin.manifest,
    CloudUploadPlugin.manifest,
    ColorPickerQRPlugin.manifest,
    TranslatePlugin.manifest,
    ShortcutsPlugin.manifest,
    LANSharePlugin.manifest,
    TeleprompterPlugin.manifest,
    NotificationsPlugin.manifest,
    LauncherPlugin.manifest,
    LocalAPIPlugin.manifest,
    MeetingStatusPlugin.manifest,
    SlackPlugin.manifest,
    // Media
    SpotifyPlugin.manifest,
    AppleMusicPlugin.manifest,
    YouTubeMusicPlugin.manifest,
    LyricsPlugin.manifest,
    AudioOutputPlugin.manifest,
    AudioWaveformPlugin.manifest,
    PerAppAudioPlugin.manifest,
    EqualizerPlugin.manifest,
    // Developer
    JiraPlugin.manifest,
    WorktreeOpenSpecPlugin.manifest,
    AIAgentsPlugin.manifest,
    GitPRMonitorPlugin.manifest,
    AIQuotaPlugin.manifest,
    NotchTerminalPlugin.manifest,
    // System
    SystemHUDPlugin.manifest,
    KeepAwakePlugin.manifest,
    BatteryPlugin.manifest,
    BluetoothBatteryPlugin.manifest,
    SystemMonitorPlugin.manifest,
    HardwareAlertsPlugin.manifest,
    CleaningLockPlugin.manifest,
    EyeBreakPlugin.manifest,
    WindowSnappingPlugin.manifest,
    DisksPlugin.manifest,
  ]

  @Test func exactDefaultEnabledPluginCountIsTwelveOfFortyEight() {
    #expect(Self.allManifests.count == 48)
    let enabled = Self.allManifests.filter(\.isEnabledByDefault)
    #expect(enabled.count == 12)

    let expectedIDs: Set<PluginID> = [
      TimersPlugin.manifest.id,
      FileShelfPlugin.manifest.id,
      CalendarPlugin.manifest.id,
      ClipboardOCRPlugin.manifest.id,
      LauncherPlugin.manifest.id,
      MicMutePlugin.manifest.id,
      SpotifyPlugin.manifest.id,
      AppleMusicPlugin.manifest.id,
      YouTubeMusicPlugin.manifest.id,
      AudioOutputPlugin.manifest.id,
      BatteryPlugin.manifest.id,
      SystemHUDPlugin.manifest.id,
    ]
    #expect(Set(enabled.map(\.id)) == expectedIDs)
  }

  @Test func freshInstallVisibleTabCountIsNine() throws {
    let hub = try makeHubWithAllManifests()
    let tabs = hub.visibleTabs
    #expect(tabs.count <= 10)
    #expect(tabs.count == 9)
  }

  @Test func allEnabledVisibleTabCountIsFifteen() throws {
    let hub = try makeHubWithAllManifests(enableAll: true)
    let tabs = hub.visibleTabs
    #expect(tabs.count <= 16)
    #expect(tabs.count == 15)
  }

  @Test func showsMemberPickerMatchesGroupDefinitions() throws {
    let hub = try makeHubWithAllManifests(enableAll: true)
    let tabsByID = Dictionary(uniqueKeysWithValues: hub.visibleTabs.map { ($0.id, $0) })

    // Music supplies its own player switcher inside NowPlayingView.
    #expect(try #require(tabsByID[PluginTabGroup.music.id]).showsMemberPicker == false)

    // Other grouped tabs show the compact member-switcher pill strip.
    let pickerGroups: [PluginTabGroup] = [.audio, .calls, .files, .devHub, .tools, .system]
    for group in pickerGroups {
      let tab = try #require(tabsByID[group.id])
      #expect(tab.showsMemberPicker == true)
      #expect(tab.members.count > 1)
    }

    // Standalone tabs never show a member picker.
    let standaloneIDs = Self.allManifests.filter { $0.tabGroup == nil }.map(\.id.rawValue)
    #expect(standaloneIDs.count == 8)
    for id in standaloneIDs {
      let tab = try #require(tabsByID[id])
      #expect(tab.showsMemberPicker == false)
      #expect(tab.members.count == 1)
    }
  }

  @Test func tabGroupCodableRoundTripAndLegacyDefault() throws {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()

    for group in [
      PluginTabGroup.music, .audio, .calls, .files, .devHub, .tools, .system,
    ] {
      let data = try encoder.encode(group)
      let decoded = try decoder.decode(PluginTabGroup.self, from: data)
      #expect(decoded == group)
      #expect(decoded.showsMemberPicker == group.showsMemberPicker)
    }

    // Older serialized JSON without `showsMemberPicker` must default to `true`.
    let legacyJSON = Data(
      #"{"id":"dev.notchhub.group.custom","name":"Custom","shortName":"Custom","systemImage":"star"}"#
        .utf8
    )
    let decodedLegacy = try decoder.decode(PluginTabGroup.self, from: legacyJSON)
    #expect(decodedLegacy.id == "dev.notchhub.group.custom")
    #expect(decodedLegacy.showsMemberPicker == true)
  }

  @Test func onboardingPresetsRemainStrictlyOrderedWithCuratedDefaults() {
    let minimal = OnboardingPreset.minimal.enabledPlugins(among: Self.allManifests)
    let essentials = OnboardingPreset.essentials.enabledPlugins(among: Self.allManifests)
    let defaults = OnboardingPreset.defaults.enabledPlugins(among: Self.allManifests)
    let everything = OnboardingPreset.everything.enabledPlugins(among: Self.allManifests)

    #expect(minimal.isStrictSubset(of: essentials))
    #expect(essentials.isStrictSubset(of: defaults))
    #expect(defaults.isStrictSubset(of: everything))
    #expect(defaults.count == 12)
    #expect(everything.count == 48)
  }

  private func makeHubWithAllManifests(enableAll: Bool = false) throws -> NotchHub {
    let hub = NotchHub(store: InMemoryStore())
    hub.host.displays = [.macBook]
    hub.host.pointer = CGPoint(x: 700, y: 500)

    func register<T: ManifestStubTag>(_ tag: T.Type) throws {
      try hub.plugins.register(ManifestStubPlugin<T>.self) { ManifestStubPlugin<T>() }
      if enableAll {
        hub.plugins.setEnabled(true, for: T.manifest.id)
      }
    }

    try register(StubTag<TimersPlugin>.self)
    try register(StubTag<FileShelfPlugin>.self)
    try register(StubTag<CalendarPlugin>.self)
    try register(StubTag<ClipboardOCRPlugin>.self)
    try register(StubTag<CameraMirrorPlugin>.self)
    try register(StubTag<MicMutePlugin>.self)
    try register(StubTag<DownloadsActivityPlugin>.self)
    try register(StubTag<WeatherPlugin>.self)
    try register(StubTag<BookmarksPlugin>.self)
    try register(StubTag<TasksPlannerPlugin>.self)
    try register(StubTag<FileConverterPlugin>.self)
    try register(StubTag<QuickCalcPlugin>.self)
    try register(StubTag<VoiceCapturePlugin>.self)
    try register(StubTag<CloudUploadPlugin>.self)
    try register(StubTag<ColorPickerQRPlugin>.self)
    try register(StubTag<TranslatePlugin>.self)
    try register(StubTag<ShortcutsPlugin>.self)
    try register(StubTag<LANSharePlugin>.self)
    try register(StubTag<TeleprompterPlugin>.self)
    try register(StubTag<NotificationsPlugin>.self)
    try register(StubTag<LauncherPlugin>.self)
    try register(StubTag<LocalAPIPlugin>.self)
    try register(StubTag<MeetingStatusPlugin>.self)
    try register(StubTag<SlackPlugin>.self)
    try register(StubTag<SpotifyPlugin>.self)
    try register(StubTag<AppleMusicPlugin>.self)
    try register(StubTag<YouTubeMusicPlugin>.self)
    try register(StubTag<LyricsPlugin>.self)
    try register(StubTag<AudioOutputPlugin>.self)
    try register(StubTag<AudioWaveformPlugin>.self)
    try register(StubTag<PerAppAudioPlugin>.self)
    try register(StubTag<EqualizerPlugin>.self)
    try register(StubTag<JiraPlugin>.self)
    try register(StubTag<WorktreeOpenSpecPlugin>.self)
    try register(StubTag<AIAgentsPlugin>.self)
    try register(StubTag<GitPRMonitorPlugin>.self)
    try register(StubTag<AIQuotaPlugin>.self)
    try register(StubTag<NotchTerminalPlugin>.self)
    try register(StubTag<SystemHUDPlugin>.self)
    try register(StubTag<KeepAwakePlugin>.self)
    try register(StubTag<BatteryPlugin>.self)
    try register(StubTag<BluetoothBatteryPlugin>.self)
    try register(StubTag<SystemMonitorPlugin>.self)
    try register(StubTag<HardwareAlertsPlugin>.self)
    try register(StubTag<CleaningLockPlugin>.self)
    try register(StubTag<EyeBreakPlugin>.self)
    try register(StubTag<WindowSnappingPlugin>.self)
    try register(StubTag<DisksPlugin>.self)

    return hub
  }
}

@MainActor
private protocol ManifestStubTag {
  static var manifest: PluginManifest { get }
}

private enum StubTag<P: NotchPlugin>: ManifestStubTag {
  static var manifest: PluginManifest { P.manifest }
}

@MainActor
private final class ManifestStubPlugin<Tag: ManifestStubTag>: NotchPlugin {
  static var manifest: PluginManifest { Tag.manifest }
  func start(context: PluginContext) {}
  func stop() {}
}
