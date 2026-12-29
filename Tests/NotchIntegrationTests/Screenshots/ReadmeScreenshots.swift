#if os(macOS)
  import AppKit
  import DevHubCore
  import NotchPluginSDK
  import NotchTestSupport
  import SwiftUI
  import Testing

  @testable import NotchCore
  @testable import PluginAIQuota
  @testable import PluginAppleMusic
  @testable import PluginAudioOutput
  @testable import PluginAudioWaveform
  @testable import PluginBattery
  @testable import PluginBluetoothBattery
  @testable import PluginBookmarks
  @testable import PluginCalendar
  @testable import PluginCameraMirror
  @testable import PluginCleaningLock
  @testable import PluginClipboardOCR
  @testable import PluginCloudUpload
  @testable import PluginColorPickerQR
  @testable import PluginDisks
  @testable import PluginDownloadsActivity
  @testable import PluginEqualizer
  @testable import PluginEyeBreak
  @testable import PluginFileConverter
  @testable import PluginFileShelf
  @testable import PluginGitPRMonitor
  @testable import PluginHardwareAlerts
  @testable import PluginJira
  @testable import PluginKeepAwake
  @testable import PluginLANShare
  @testable import PluginLauncher
  @testable import PluginLyrics
  @testable import PluginMeetingStatus
  @testable import PluginMicMute
  @testable import PluginNotchTerminal
  @testable import PluginNotifications
  @testable import PluginPerAppAudio
  @testable import PluginQuickCalc
  @testable import PluginShortcuts
  @testable import PluginSlack
  @testable import PluginSpotify
  @testable import PluginTeleprompter
  @testable import PluginSystemHUD
  @testable import PluginSystemMonitor
  @testable import PluginTasksPlanner
  @testable import PluginTimers
  @testable import PluginTranslate
  @testable import PluginVoiceCapture
  @testable import PluginWeather
  @testable import PluginWindowSnapping
  @testable import PluginYouTubeMusic

  /// Lives outside the suite, because a macro cannot refer to the type it is attached to.
  private let folder = ProcessInfo.processInfo.environment["NOTCH_SCREENSHOTS"]
    .map { URL(filePath: $0, directoryHint: .isDirectory) }

  /// Photographs the real notch window for the README. Runs only when asked to:
  ///
  ///     NOTCH_SCREENSHOTS=docs/screenshots swift test --filter ReadmeScreenshots
  ///
  /// Liquid Glass exists only in the window server, so this covers the main display for a few
  /// seconds and needs the Screen Recording permission.
  @Suite(.enabled(if: folder != nil))
  @MainActor
  struct ReadmeScreenshots {
    @Test func capture() async throws {
      let folder = try #require(folder)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let demo = try await DemoHub()
      let host = demo.hub.host
      let stage = try await NotchStage(hub: demo.hub)
      defer { stage.close() }
      let expanded = CGSize(width: 760, height: 360)

      // The compact notch shows two activities. The track comes before the Pomodoro, so that its
      // cover appears as the thumbnail beside the remaining time.
      try await demo.waitForArtworkThumbnail()
      try await stage.capture(
        CGSize(width: 520, height: 96), to: folder.appending(path: "compact-notch.png"))
      try demo.startPomodoro()

      func shoot(_ plugin: PluginManifest, as name: String) async throws {
        host.selectedPlugin = plugin.id
        try await stage.capture(expanded, to: folder.appending(path: "\(name).png"))
      }

      // More than four activities do not fit beside the camera housing, so each state that adds
      // one is undone before the next screenshot.
      host.expand()
      demo.muteMicrophone()
      try await shoot(MicMutePlugin.manifest, as: "expanded-mic-mute")
      demo.unmuteMicrophone()

      try demo.startStopwatch()
      try await shoot(TimersPlugin.manifest, as: "expanded-timers")
      try demo.resetStopwatch()

      try demo.stageFiles()
      try await shoot(FileShelfPlugin.manifest, as: "expanded-shelf")
      try demo.clearShelf()

      try await shoot(CalendarPlugin.manifest, as: "expanded-calendar")
      try await shoot(ClipboardOCRPlugin.manifest, as: "expanded-clipboard")
      try await demo.recognizeScreenText()
      try await shoot(ClipboardOCRPlugin.manifest, as: "expanded-screen-ocr")
      try demo.dismissScreenText()
      try await shoot(CameraMirrorPlugin.manifest, as: "expanded-camera")

      try await demo.startDownloads()
      try await shoot(DownloadsActivityPlugin.manifest, as: "expanded-downloads")
      try await demo.finishDownloads()

      try await demo.showWeather()
      try await shoot(WeatherPlugin.manifest, as: "expanded-weather")
      try await shoot(BookmarksPlugin.manifest, as: "expanded-bookmarks")
      try await demo.connectPlanner()
      try await shoot(TasksPlannerPlugin.manifest, as: "expanded-tasks")
      try await demo.connectReminders()
      try await shoot(TasksPlannerPlugin.manifest, as: "expanded-tasks-reminders")

      try demo.utilities.stagePhotos()
      try await shoot(FileConverterPlugin.manifest, as: "expanded-converter")
      try demo.utilities.clearConverter()

      try await shoot(QuickCalcPlugin.manifest, as: "expanded-quick-calc")

      try await demo.utilities.hearVoiceCommand()
      try await shoot(VoiceCapturePlugin.manifest, as: "expanded-voice")
      try demo.utilities.dismissVoiceCommand()

      try await demo.utilities.hearDictation()
      try await shoot(VoiceCapturePlugin.manifest, as: "expanded-voice-dictation")
      try demo.utilities.dismissDictation()

      try await demo.utilities.showCloudUploadConnect()
      try await shoot(CloudUploadPlugin.manifest, as: "expanded-cloud-upload-connect")
      try await demo.utilities.uploadReport()
      try await shoot(CloudUploadPlugin.manifest, as: "expanded-cloud-upload")

      try await demo.utilities.pickColors()
      try await shoot(ColorPickerQRPlugin.manifest, as: "expanded-color-picker")

      try await demo.utilities.translate()
      try await shoot(TranslatePlugin.manifest, as: "expanded-translate")

      try await demo.utilities.showShortcuts()
      try await shoot(ShortcutsPlugin.manifest, as: "expanded-shortcuts")

      try await demo.utilities.shareOnLAN()
      try await shoot(LANSharePlugin.manifest, as: "expanded-lan-share")
      try demo.utilities.stopLANShare()

      try await shoot(TeleprompterPlugin.manifest, as: "expanded-teleprompter")

      try await demo.utilities.showNotifications()
      try await shoot(NotificationsPlugin.manifest, as: "expanded-notifications")
      try demo.utilities.clearNotifications()

      try await demo.tools.showLauncherResults()
      try await shoot(LauncherPlugin.manifest, as: "expanded-launcher")
      try demo.tools.clearLauncher()

      try await demo.tools.startMeetingCall()
      try await shoot(MeetingStatusPlugin.manifest, as: "expanded-meeting-status")
      try await demo.tools.endMeetingCall()

      try await demo.tools.showSlackMentions()
      try await shoot(SlackPlugin.manifest, as: "expanded-slack")

      try await shoot(AppleMusicPlugin.manifest, as: "expanded-media")

      try await demo.tools.playSpotify()
      try await shoot(SpotifyPlugin.manifest, as: "expanded-spotify-queue")
      try demo.tools.stopSpotify()

      try await demo.playYouTubeMusic()
      try await shoot(YouTubeMusicPlugin.manifest, as: "expanded-youtube-music")
      try await demo.stopYouTubeMusic()

      try await demo.showLyrics()
      try await shoot(LyricsPlugin.manifest, as: "expanded-lyrics")
      try demo.hideLyricsActivity()

      try await shoot(AudioOutputPlugin.manifest, as: "expanded-audio-output")
      try await demo.connectWaveform()
      try await shoot(AudioWaveformPlugin.manifest, as: "expanded-audio-waveform")

      try await demo.utilities.connectMixer()
      try await shoot(PerAppAudioPlugin.manifest, as: "expanded-per-app-audio")
      try await demo.utilities.connectEqualizer()
      try await shoot(EqualizerPlugin.manifest, as: "expanded-equalizer")

      try await demo.connectPullRequests()
      try await shoot(GitPRMonitorPlugin.manifest, as: "expanded-pull-requests")
      try demo.disconnectPullRequests()

      try await demo.configureAIQuota()
      try await shoot(AIQuotaPlugin.manifest, as: "expanded-ai-quota")
      try demo.clearAIQuota()

      try await shoot(SystemHUDPlugin.manifest, as: "expanded-system-hud")
      try demo.startKeepAwake()
      try await shoot(KeepAwakePlugin.manifest, as: "expanded-keep-awake")
      try demo.stopKeepAwake()
      try demo.showBatteryInNotch()
      try await shoot(BatteryPlugin.manifest, as: "expanded-battery")

      try await demo.connectBluetoothAccessories()
      try await shoot(BluetoothBatteryPlugin.manifest, as: "expanded-bluetooth")
      await demo.disconnectBluetoothAccessories()

      try await shoot(SystemMonitorPlugin.manifest, as: "expanded-system-monitor")

      try await demo.plugInSlowCable()
      try await shoot(HardwareAlertsPlugin.manifest, as: "expanded-hardware-alerts")
      try demo.dismissHardwareAlerts()

      try await demo.utilities.runTerminalCommand()
      try await shoot(NotchTerminalPlugin.manifest, as: "expanded-terminal")
      try demo.utilities.clearTerminal()

      try await demo.utilities.lockForCleaning()
      try await shoot(CleaningLockPlugin.manifest, as: "expanded-cleaning-lock")
      try await demo.utilities.unlockCleaning()

      try await demo.utilities.startEyeBreakCycle()
      try await shoot(EyeBreakPlugin.manifest, as: "expanded-eye-break")
      try demo.utilities.stopEyeBreak()

      // The tab picks its section when its view is created, so leave and come back to it.
      host.selectedPlugin = WindowSnappingPlugin.manifest.id
      try await Task.sleep(for: .milliseconds(500))
      try demo.utilities.showMovementReminder()
      try await shoot(EyeBreakPlugin.manifest, as: "expanded-breaks-movement")
      try demo.utilities.stopMovementReminders()

      try await demo.utilities.snapWindow()
      try await shoot(WindowSnappingPlugin.manifest, as: "expanded-window-snapping")
      try await shoot(DisksPlugin.manifest, as: "expanded-disks")

      try await demo.startAgents()
      try await shoot(JiraPlugin.manifest, as: "expanded-devhub")

      host.openCommandPalette()
      try await stage.capture(
        expanded, typing: "app", to: folder.appending(path: "command-palette.png"))

      try await stage.captureSettings(tab: 0, to: folder.appending(path: "settings-general.png"))
      // The window is 520 pt high, so the categories cannot be open as well. Only External
      // Plugins is opened, with its Community Catalog, and the list is scrolled just far enough to
      // show that row below the search field with Collapse All.
      try await stage.captureSettings(
        tab: 1, clicking: [CGPoint(x: 270, y: 380)], scrollTo: .bottom(minus: 23),
        to: folder.appending(path: "settings-plugins.png"))
      try await stage.captureOnboarding(to: folder.appending(path: "onboarding.png"))
    }
  }

  /// The notch window as the app builds it, on a display that is told to have a camera housing and
  /// in front of a plain backdrop.
  @MainActor
  final class NotchStage {
    private static let housing = CGSize(width: 184, height: 32)
    /// Long enough for every animation, and for artwork and tickets to load.
    private static let settlingTime = Duration.seconds(2)

    private let hub: NotchHub
    private let screen: NSScreen
    private let backdrop: NSWindow
    private let panel = NotchPanel()

    init(
      hub: NotchHub, wallpaper: GlassDarknessWallpaper = .dusk, content: NSView? = nil
    ) async throws {
      self.hub = hub
      // Without a trackpad, as on most build machines, scroll bars would be wide and permanent.
      UserDefaults.standard.setVolatileDomain(
        ["AppleShowScrollBars": "WhenScrolling"], forName: UserDefaults.argumentDomain)
      NSApplication.shared.setActivationPolicy(.accessory)
      Self.runEventLoop()
      try Self.useRetinaMode()
      try await waitUntil { NSScreen.screens.first?.backingScaleFactor == 2 }
      screen = try #require(NSScreen.screens.first)

      let level = NSWindow.Level.statusBar.rawValue
      backdrop = NSWindow(
        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      backdrop.isReleasedWhenClosed = false
      backdrop.level = NSWindow.Level(level + 1)
      backdrop.contentView = NSHostingView(rootView: GlassDarknessBackdrop(wallpaper: wallpaper))
      backdrop.setFrame(screen.frame, display: true)
      backdrop.orderFrontRegardless()

      let side = (screen.frame.width - Self.housing.width) / 2
      hub.host.displays = [
        DisplayMetrics(
          id: 1, frame: screen.frame, safeAreaTop: Self.housing.height, auxiliaryLeftWidth: side,
          auxiliaryRightWidth: side, menuBarHeight: Self.housing.height, isBuiltIn: true)
      ]
      panel.level = NSWindow.Level(level + 2)
      panel.contentView = NotchSurfaceView(content: content ?? NotchHostingView(hub: hub))
      panel.setFrame(try #require(hub.presentation).canvas, display: true)
      panel.orderFrontRegardless()
    }

    func setWallpaper(_ wallpaper: GlassDarknessWallpaper) {
      backdrop.contentView = NSHostingView(rootView: GlassDarknessBackdrop(wallpaper: wallpaper))
    }

    func close() {
      panel.orderOut(nil)
      backdrop.orderOut(nil)
    }

    /// Saves the area of `size` below the middle of the display's top edge, after entering `text`
    /// in the focused field.
    func capture(_ size: CGSize, typing text: String? = nil, to file: URL) async throws {
      panel.acceptsKeyboard = try #require(hub.presentation).acceptsKeyboard
      if panel.acceptsKeyboard {
        panel.makeKeyAndOrderFront(nil)
      } else {
        // With keyboard navigation turned on, SwiftUI would draw a focus ring in the first tab.
        panel.makeFirstResponder(nil)
      }
      try await Task.sleep(for: Self.settlingTime)
      #expect(panel.isKeyWindow == panel.acceptsKeyboard)
      if let text {
        let editor = try #require(panel.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
        try await Task.sleep(for: Self.settlingTime)
      }
      let x = (screen.frame.width - size.width) / 2
      try await ProcessRunner().output(
        of: ProcessCommand(
          executable: URL(filePath: "/usr/sbin/screencapture"),
          arguments: [
            "-x", "-R", "\(Int(x)),0,\(Int(size.width)),\(Int(size.height))",
            file.path(percentEncoded: false),
          ],
          environment: [:]))
      let image = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
      #expect(image.pixelsWide == Int(size.width) * 2)
    }

    /// Saves the Settings window, opened on the tab at `index`, without its shadow. The notch is
    /// hidden meanwhile, so that it does not show through the top of the window.
    func captureSettings(
      tab index: Int, clicking points: [CGPoint] = [], scrollTo scroll: SettingsScroll = .top,
      to file: URL
    ) async throws {
      panel.orderOut(nil)
      defer { panel.orderFrontRegardless() }
      let window = NSWindow(
        contentViewController: NSHostingController(rootView: SettingsView(hub: hub)))
      window.styleMask = [.titled, .closable]
      window.title = "Notch Hub Settings"
      window.isReleasedWhenClosed = false
      window.level = NSWindow.Level(NSWindow.Level.statusBar.rawValue + 3)
      window.setFrameTopLeftPoint(
        NSPoint(x: screen.frame.midX - window.frame.width / 2, y: screen.frame.maxY - 80))
      window.orderFrontRegardless()
      defer { window.orderOut(nil) }
      if index > 0 {
        let tabs = try #require(Self.tabView(in: window.contentView))
        tabs.selectTabViewItem(at: index)
      }
      try await Task.sleep(for: Self.settlingTime)
      // The Plugins tab starts with every category collapsed, so open what the screenshot shows
      // with a click.
      for point in points {
        Self.click(at: point, in: window)
        try await Task.sleep(for: .milliseconds(600))
      }
      if !points.isEmpty {
        // The clicks made the window key, which colors its buttons and switches.
        window.resignKey()
        NSApp.deactivate()
      }
      if case .bottom(let margin) = scroll, let scrollView = Self.scrollView(in: window.contentView)
      {
        let documentHeight = scrollView.documentView?.frame.height ?? 0
        let end = documentHeight - scrollView.contentView.bounds.height
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, end - margin)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
      }
      try await Task.sleep(for: Self.settlingTime)
      try await ProcessRunner().output(
        of: ProcessCommand(
          executable: URL(filePath: "/usr/sbin/screencapture"),
          arguments: [
            "-x", "-o", "-l", "\(window.windowNumber)", file.path(percentEncoded: false),
          ],
          environment: [:]))
    }

    /// Saves the first-run onboarding window as the app builds it, over the demo's plugins, with
    /// nothing applied: no button is pressed and the window is not closed (closing counts as Skip).
    func captureOnboarding(to file: URL) async throws {
      panel.orderOut(nil)
      defer { panel.orderFrontRegardless() }
      let controller = hub.makeOnboardingController()
      let window = NSWindow(
        contentViewController: NSHostingController(
          rootView: OnboardingView(controller: controller) {}))
      window.title = NotchStrings.string("Welcome to Notch Hub")
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.level = NSWindow.Level(NSWindow.Level.statusBar.rawValue + 3)
      window.setFrameTopLeftPoint(
        NSPoint(x: screen.frame.midX - window.frame.width / 2, y: screen.frame.maxY - 80))
      window.orderFrontRegardless()
      defer { window.orderOut(nil) }
      try await Task.sleep(for: Self.settlingTime)
      try await ProcessRunner().output(
        of: ProcessCommand(
          executable: URL(filePath: "/usr/sbin/screencapture"),
          arguments: [
            "-x", "-o", "-l", "\(window.windowNumber)", file.path(percentEncoded: false),
          ],
          environment: [:]))
    }

    enum SettingsScroll {
      case top
      /// The end of the list, moved back by that many points.
      case bottom(minus: CGFloat)
    }

    /// Clicks at `point`, measured in points from the top left corner of the window, the way a
    /// mouse would. SwiftUI offers no other way to open the sections of Settings from outside.
    private static func click(at point: CGPoint, in window: NSWindow) {
      let location = NSPoint(x: point.x, y: window.frame.height - point.y)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        if let event { window.sendEvent(event) }
      }
    }

    private static func scrollView(in view: NSView?) -> NSScrollView? {
      guard let view else { return nil }
      if let scrollView = view as? NSScrollView { return scrollView }
      return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private static func tabView(in view: NSView?) -> NSTabView? {
      guard let view else { return nil }
      if let tabs = view as? NSTabView { return tabs }
      return view.subviews.lazy.compactMap { tabView(in: $0) }.first
    }

    /// Gives AppKit the event loop that `swift test` lacks, until the process exits. Asking for
    /// events one by one would end the process, because AppKit then stops the main run loop.
    private static func runEventLoop() {
      RunLoop.main.perform {
        MainActor.assumeIsolated { NSApp.run() }
      }
    }

    /// Lasts until the process exits.
    private static func useRetinaMode() throws {
      guard NSScreen.screens.first?.backingScaleFactor != 2 else { return }
      let display = CGMainDisplayID()
      let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
      let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
      let mode = try #require(
        modes.filter { $0.pixelWidth == 2 * $0.width && $0.width >= 800 }
          .max { $0.width < $1.width },
        "No Retina mode among \(modes.map { "\($0.width)x\($0.height)@\($0.pixelWidth)" })")
      #expect(CGDisplaySetDisplayMode(display, mode, nil) == .success)
    }
  }

  /// Backdrops that show how translucent the notch glass is: the dark and colorful one of the README
  /// screenshots, and light ones for judging whether white text stays readable.
  enum GlassDarknessWallpaper: String, CaseIterable {
    case dusk
    /// Like a bright macOS wallpaper: pale blues, cream and a warm band.
    case light
    /// The worst case for white text: almost white, with one bright warm area under the notch.
    case bright

    fileprivate var colors: [Color] {
      switch self {
      case .dusk:
        [
          Color(red: 0.10, green: 0.12, blue: 0.30), Color(red: 0.14, green: 0.13, blue: 0.36),
          Color(red: 0.08, green: 0.18, blue: 0.34), Color(red: 0.24, green: 0.14, blue: 0.42),
          Color(red: 0.12, green: 0.28, blue: 0.50), Color(red: 0.10, green: 0.34, blue: 0.44),
          Color(red: 0.05, green: 0.06, blue: 0.14), Color(red: 0.16, green: 0.08, blue: 0.24),
          Color(red: 0.04, green: 0.08, blue: 0.16),
        ]
      case .light:
        [
          Color(red: 0.70, green: 0.84, blue: 0.98), Color(red: 0.82, green: 0.90, blue: 0.99),
          Color(red: 0.93, green: 0.88, blue: 0.97), Color(red: 0.62, green: 0.78, blue: 0.96),
          Color(red: 0.96, green: 0.93, blue: 0.90), Color(red: 0.99, green: 0.82, blue: 0.72),
          Color(red: 0.55, green: 0.70, blue: 0.92), Color(red: 0.88, green: 0.80, blue: 0.95),
          Color(red: 0.98, green: 0.74, blue: 0.62),
        ]
      case .bright:
        [
          Color(red: 0.97, green: 0.96, blue: 0.92), Color(red: 1.0, green: 0.97, blue: 0.80),
          Color(red: 0.96, green: 0.97, blue: 0.99), Color(red: 0.99, green: 0.98, blue: 0.95),
          Color(red: 1.0, green: 0.93, blue: 0.55), Color(red: 0.98, green: 0.98, blue: 0.96),
          Color(red: 0.95, green: 0.97, blue: 1.0), Color(red: 1.0, green: 0.99, blue: 0.97),
          Color(red: 0.96, green: 0.96, blue: 0.96),
        ]
      }
    }
  }

  struct GlassDarknessBackdrop: View {
    let wallpaper: GlassDarknessWallpaper

    var body: some View {
      MeshGradient(
        width: 3, height: 3,
        points: [
          [0, 0], [0.5, 0], [1, 0], [0, 0.35], [0.5, 0.3], [1, 0.4], [0, 1], [0.5, 1], [1, 1],
        ],
        colors: wallpaper.colors
      )
      .ignoresSafeArea()
    }
  }
#endif
