#if os(macOS)
  import AppKit
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import PluginMediaCore
  import SwiftUI
  import Testing

  @testable import PluginClipboardOCR
  @testable import PluginCloudUpload
  @testable import PluginDisks
  @testable import PluginEyeBreak
  @testable import PluginLauncher
  @testable import PluginMeetingStatus
  @testable import PluginSlack
  @testable import PluginSpotify
  @testable import PluginTasksPlanner
  @testable import PluginVoiceCapture

  /// The states that the README screenshots show, built without a window, a screen or the
  /// screenshot generator: each one has to be what its picture is meant to show, and its tab has to
  /// fit the 608 × 192 pt of the expanded notch. Everything behind the plugins is a fake.
  @MainActor
  struct DemoViewsTests {
    private static let bounds = CGSize(width: 608, height: 192)

    private let store = InMemoryStore()
    private let hub: NotchHub

    init() {
      hub = NotchHub(store: store)
    }

    /// Builds the tab of a plugin and measures it against the content area of the notch.
    private func expectTabFits(
      _ manifest: PluginManifest, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
      let plugin = try #require(
        hub.plugins.activePlugin(manifest.id), sourceLocation: sourceLocation)
      let view = try #require(plugin.makeExpandedView(), sourceLocation: sourceLocation)
      let size = NSHostingController(rootView: view).sizeThatFits(in: Self.bounds)
      #expect(
        size.width <= Self.bounds.width + 0.5, "\(manifest.name) is \(size.width) pt wide",
        sourceLocation: sourceLocation)
      #expect(
        size.height <= Self.bounds.height + 0.5, "\(manifest.name) is \(size.height) pt high",
        sourceLocation: sourceLocation)
      #expect(size.width > 0 && size.height > 0, sourceLocation: sourceLocation)
    }

    private func activityTitles(of manifest: PluginManifest) -> [String] {
      hub.activities.ranked.filter { $0.id.plugin == manifest.id }.map(\.activity.title)
    }

    // MARK: Disks

    @Test func disksListsTheThreeExternalVolumes() throws {
      let tools = DemoTools(hub: hub, store: store)
      try tools.registerSystem()

      let model = try tools.disksModel()
      #expect(model.volumes.map(\.displayName) == ["Backup", "SD", "STICK"])
      #expect(activityTitles(of: DisksPlugin.manifest).isEmpty)
      try expectTabFits(DisksPlugin.manifest)
    }

    // MARK: Meeting Status

    @Test func meetingStatusShowsACallAndAWeekOfHistory() async throws {
      let tools = DemoTools(hub: hub, store: store)
      try tools.registerEveryday()
      try await tools.startMeetingCall()

      let model = try tools.meetingModel()
      #expect(model.isInCall)
      #expect(model.callAppName == "Zoom")
      #expect(model.snapshot.isCameraInUse)
      let days = model.weekDays()
      #expect(days.count == 7)
      #expect(days.filter { $0.seconds > 0 }.count >= 5)
      #expect(model.weekTotalMinutes() >= 42 + 75 + 95 + 28 + 61)
      #expect(activityTitles(of: MeetingStatusPlugin.manifest) == ["In a call · Zoom"])
      try expectTabFits(MeetingStatusPlugin.manifest)

      // Hanging up must not leave "In a call" behind in the compact notch.
      try await tools.endMeetingCall()
      #expect(!model.isInCall)
      #expect(activityTitles(of: MeetingStatusPlugin.manifest).isEmpty)
    }

    // MARK: Slack

    @Test func slackShowsFiveMentionsWithNamesAndUnreadCount() async throws {
      let tools = DemoTools(hub: hub, store: store)
      try tools.registerEveryday()
      try await tools.showSlackMentions()

      let model = try tools.slackModel()
      #expect(model.configuration.hasToken)
      #expect(model.mentions.count == 4)
      #expect(Set(model.mentions.map(\.kind)) == [.channel, .directMessage, .groupMessage])
      #expect(model.mentions.contains { $0.preview.count > 200 })
      #expect(model.unreadCount == 3)
      #expect(model.mentions.map { model.authorName(of: $0) }.contains("Maria Kowalska"))
      try expectTabFits(SlackPlugin.manifest)
    }

    // MARK: Launcher

    @Test func launcherShowsAnAppASnippetASettingAndFiles() async throws {
      let tools = DemoTools(hub: hub, store: store)
      try tools.registerEveryday()
      try await tools.showLauncherResults()

      let model = try tools.launcherModel()
      #expect(model.query == "not")
      let kinds = Set(model.results.map(\.kind))
      #expect(kinds == [.app, .snippet, .systemSetting, .file])
      #expect(model.results.contains { $0.title == "Notes" })
      try expectTabFits(LauncherPlugin.manifest)

      try tools.clearLauncher()
      #expect(model.query.isEmpty)
      #expect(!model.results.contains { $0.kind == .file })
    }

    // MARK: Breaks

    @Test func breaksShowsAMovementReminderAndEndsItsActivity() throws {
      let utilities = DemoUtilities(hub: hub)
      try utilities.registerSystem()
      try utilities.showMovementReminder()

      let plugin = try #require(
        hub.plugins.activePlugin(EyeBreakPlugin.manifest.id) as? EyeBreakPlugin)
      let movement = try #require(plugin.movementModel)
      #expect(movement.state.isDue)
      #expect(plugin.model?.state.isBreakDue == false)
      #expect(activityTitles(of: EyeBreakPlugin.manifest).count == 1)
      try expectTabFits(EyeBreakPlugin.manifest)

      try utilities.stopMovementReminders()
      #expect(movement.state == .idle)
      #expect(activityTitles(of: EyeBreakPlugin.manifest).isEmpty)
    }

    // MARK: Spotify

    @Test func spotifyPlaysATrackWithFiveQueuedTracks() async throws {
      let media = MediaCoordinator { _ in Data() }
      let tools = DemoTools(hub: hub, store: store)
      try tools.registerSpotify(media: media)
      try await tools.playSpotify()

      let session = try #require(media.session(SpotifyFixture.source))
      #expect(session.isPlaying)
      #expect(session.snapshot?.track.title == "Paper Planes")
      #expect(
        session.upNext.map(\.title) == [
          "Glass Houses", "Night Shift", "Low Tide", "Static Hearts", "Wide Awake",
        ])
      #expect(try tools.spotifyQueue().connection == .connected)
      try expectTabFits(SpotifyPlugin.manifest)

      try tools.stopSpotify()
      await settle()
      #expect(media.session(SpotifyFixture.source)?.snapshot == nil)
    }

    // MARK: Cloud Upload

    @Test func cloudUploadAsksForAnAccountAfterTheTokenIsGone() async throws {
      let utilities = DemoUtilities(hub: hub)
      try utilities.registerEveryday()
      let plugin = try #require(
        hub.plugins.activePlugin(CloudUploadPlugin.manifest.id) as? CloudUploadPlugin)
      let model = try #require(plugin.model)

      try await utilities.uploadReport()
      #expect(model.hasConfiguredSelectedProvider)

      try await utilities.showCloudUploadConnect()
      #expect(!model.hasConfiguredSelectedProvider)
      #expect(model.configuration.selectedProvider == .googleDrive)
      #expect(model.notice == nil)
      try expectTabFits(CloudUploadPlugin.manifest)
    }

    // MARK: Voice Capture

    @Test func voiceCaptureShowsADictationReadyToInsert() async throws {
      let utilities = DemoUtilities(hub: hub)
      try utilities.registerEveryday()
      try await utilities.hearDictation()

      let plugin = try #require(
        hub.plugins.activePlugin(VoiceCapturePlugin.manifest.id) as? VoiceCapturePlugin)
      let model = try #require(plugin.model)
      #expect(model.insertion.hasPending)
      #expect(model.insertion.targetName == "Notes")
      #expect(model.insertion.previewText?.hasPrefix("Let's move the design review") == true)
      #expect(model.phase == .idle)
      #expect(activityTitles(of: VoiceCapturePlugin.manifest) == ["Dictation ready"])
      try expectTabFits(VoiceCapturePlugin.manifest)

      try utilities.dismissDictation()
      #expect(!model.insertion.hasPending)
      #expect(activityTitles(of: VoiceCapturePlugin.manifest).isEmpty)
    }

    // MARK: Clipboard & OCR

    @Test func clipboardShowsRecognizedScreenText() async throws {
      let clipboard = DemoClipboard()
      let services = clipboard.services(thumbnail: Data())
      try hub.plugins.register(ClipboardOCRPlugin.self) { ClipboardOCRPlugin(services: services) }
      let plugin = try #require(
        hub.plugins.activePlugin(ClipboardOCRPlugin.manifest.id) as? ClipboardOCRPlugin)
      let screen = try #require(plugin.model).screenOCR

      try await clipboard.recognizeScreenText(in: screen)
      let text = try #require(screen.displayText)
      #expect(text.hasPrefix("Release checklist: v2.4"))
      #expect(text.split(separator: "\n").count == 5)
      #expect(activityTitles(of: ClipboardOCRPlugin.manifest) == ["Screen text"])
      // Nothing was captured from a real screen: the fake took the one selection.
      #expect(clipboard.screenOCR.capturer.selections == [.screenOCRSample])
      try expectTabFits(ClipboardOCRPlugin.manifest)

      screen.dismiss()
      #expect(screen.displayText == nil)
      #expect(activityTitles(of: ClipboardOCRPlugin.manifest).isEmpty)
    }

    // MARK: Tasks & Planner

    @Test func plannerShowsRemindersOnceTheInboxIsInTheWeek() async throws {
      let planner = DemoPlanner()
      try hub.plugins.register(TasksPlannerPlugin.self) { planner.makePlugin() }
      hub.plugins.setEnabled(true, for: TasksPlannerPlugin.manifest.id)
      let plugin = try #require(
        hub.plugins.activePlugin(TasksPlannerPlugin.manifest.id) as? TasksPlannerPlugin)
      let model = try #require(plugin.model)

      try await planner.connectReminders(model)
      #expect(model.isRemindersConnected)
      #expect(model.reminderAccess == .granted)
      #expect(model.sortedReminders.map(\.title).first == "Submit the expense report")
      #expect(model.sortedReminders.count == 4)
      #expect(model.board.inbox.isEmpty)
      try expectTabFits(TasksPlannerPlugin.manifest)
    }
  }
#endif
