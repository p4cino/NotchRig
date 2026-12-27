#if os(macOS)
  import AppKit
  import DevHubCore
  import NotchPluginSDK
  import SwiftUI
  import Testing

  @testable import NotchCore
  @testable import PluginAIAgents
  @testable import PluginAIQuota
  @testable import PluginAppleMusic
  @testable import PluginAudioOutput
  @testable import PluginAudioWaveform
  @testable import PluginBattery
  @testable import PluginBluetoothBattery
  @testable import PluginBookmarks
  @testable import PluginCalendar
  @testable import PluginCameraMirror
  @testable import PluginClipboardOCR
  @testable import PluginDownloadsActivity
  @testable import PluginFileShelf
  @testable import PluginGitPRMonitor
  @testable import PluginHardwareAlerts
  @testable import PluginJira
  @testable import PluginKeepAwake
  @testable import PluginLyrics
  @testable import PluginMediaCore
  @testable import PluginMicMute
  @testable import PluginSpotify
  @testable import PluginSystemHUD
  @testable import PluginSystemMonitor
  @testable import PluginTasksPlanner
  @testable import PluginTimers
  @testable import PluginWeather
  @testable import PluginYouTubeMusic
  @testable import PluginWorktreeOpenSpec

  /// Every built-in plugin with invented data. The plugins are the real ones; only the outside
  /// world behind them (calendar, player, Jira, agent) is replaced.
  @MainActor
  final class DemoHub {
    let hub: NotchHub
    /// The plugins of Waves 4 and 5.
    let utilities: DemoUtilities

    private let store = InMemoryStore()
    private let clock = OffsetClock()
    private let youTubeBridge = DemoYouTubeMusicBridge()
    private let microphone = MockMicrophone(state: .live)
    private let lyricsTransport = DemoLyricsTransport()
    private let documents = DemoDocuments()
    private let bluetooth = FakeBluetoothSource()
    private let bluetoothBattery = FakeBatteryReader()
    private let bluetoothClock = TestClock()
    private let hardware = FakeHardwareEventSource()
    private let hardwareClock = ManualAlertClock()
    private let downloads: FakeDownloadsFolder
    private let bookmarkLibrary: BookmarkLibrary
    private let taskStore = FakeTaskStore(
      tasks: DemoProductivity.tasks(), notes: DemoProductivity.notes())
    private let plannerEvents = MockPlannerEventSource(access: .granted)
    private var media: MediaCoordinator?
    private let repository: TemporaryRepository

    init() async throws {
      hub = NotchHub(store: store)
      utilities = DemoUtilities(hub: hub)
      downloads = FakeDownloadsFolder(clock: TestClock())
      bookmarkLibrary = try DemoProductivity.bookmarks()
      plannerEvents.stored = DemoProductivity.events()
      repository = try await TemporaryRepository()
      try repository.installOpenSpec()
      try registerEveryday()
      try registerMedia()
      try registerDeveloper()
      try registerSystem()
      // The battery is always in the notch by default, which would crowd the compact screenshot.
      try plugin(BatteryPlugin.self).model?.preferences.visibility = .whenChargingOrLow
      try await waitUntil { self.hub.activities.ranked.count == 2 }
    }

    // MARK: State

    /// Second Pomodoro with 17:42 left.
    func startPomodoro() throws {
      let timers = try #require(plugin(TimersPlugin.self).model)
      clock.offset = 17 * 60 + 42 - 25 * 60
      timers.startPomodoro()
      timers.skipPhase()
      timers.skipPhase()
      clock.offset = 0
    }

    func startStopwatch() throws {
      let timers = try #require(plugin(TimersPlugin.self).model)
      clock.offset = -754
      timers.startStopwatch()
      for offset in [-481.0, -166] {
        clock.offset = offset
        timers.recordLap()
      }
      clock.offset = 0
    }

    func resetStopwatch() throws {
      try #require(plugin(TimersPlugin.self).model).resetStopwatch()
    }

    /// A YouTube Music tab in Chrome that is playing. It stays idle until asked for, because a
    /// playing track would add a second Live Activity to the compact notch.
    func playYouTubeMusic() async throws {
      try await setYouTubeMusic(playing: true)
    }

    func stopYouTubeMusic() async throws {
      try await setYouTubeMusic(playing: false)
    }

    private func setYouTubeMusic(playing: Bool) async throws {
      let media = try #require(media)
      let source = YouTubeMusicProvider.defaultSource.id
      youTubeBridge.isPlaying = playing
      media.refresh(source)
      try await waitUntil { (media.session(source)?.snapshot != nil) == playing }
    }

    /// Leaves one ticket ready for review and an agent at work on another.
    func startAgents() async throws {
      let jira = try #require(plugin(JiraPlugin.self).model)
      jira.configuration.site = "example.atlassian.net"
      jira.configuration.email = "me@example.com"
      jira.configuration.mode = .proposeAndApply
      let workspaces = try #require(plugin(WorktreeOpenSpecPlugin.self).model)
      workspaces.configuration.mappings = [repository.mapping()]
      let agents = try #require(plugin(AIAgentsPlugin.self).model)
      let runner = try #require(agents.runners.first)

      let reviewed = try issueKey("APP-131")
      workspaces.start(
        WorkRequest(
          item: WorkItem(key: reviewed, summary: "Speed up cold start"), mode: .propose,
          runner: runner))
      try await waitUntil { workspaces.status(of: reviewed) == "Ready for review" }
      workspaces.acknowledgeResults()

      let running = try issueKey("APP-128")
      workspaces.start(
        WorkRequest(
          item: WorkItem(key: running, summary: "Add passkey sign-in"), mode: .proposeAndApply,
          runner: runner))
      try await waitUntil { agents.runs.first?.currentStep == "Edit" }
    }

    /// Four files on the shelf, as if they had just been dropped on the notch.
    func stageFiles() throws {
      try plugin(FileShelfPlugin.self).receiveDroppedFiles(documents.files())
    }

    func clearShelf() throws {
      try #require(plugin(FileShelfPlugin.self).model).clear()
    }

    /// Someone else muted the microphone, which puts a badge in the compact notch.
    func muteMicrophone() {
      microphone.simulateExternalChange(.muted)
    }

    func unmuteMicrophone() {
      microphone.simulateExternalChange(.live)
    }

    /// Connects the Pull Requests plugin, which then shows what its provider returns.
    func connectPullRequests() async throws {
      let model = try #require(plugin(GitPRMonitorPlugin.self).model)
      model.configuration.isConnected = true
      try await waitUntil { model.snapshot != nil }
    }

    func disconnectPullRequests() throws {
      try #require(plugin(GitPRMonitorPlugin.self).model).configuration.isConnected = false
    }

    func showBatteryInNotch() throws {
      try plugin(BatteryPlugin.self).model?.preferences.visibility = .always
    }

    func startKeepAwake() throws {
      try #require(plugin(KeepAwakePlugin.self).model).activate(
        preset: .oneHour, mode: .preventDisplaySleep)
    }

    func stopKeepAwake() throws {
      try #require(plugin(KeepAwakePlugin.self).model).deactivate()
    }

    /// Looks the song of the Apple Music demo up in LRCLIB.
    func showLyrics() async throws {
      lyricsTransport.makeAvailable()
      let lyrics = try #require(plugin(LyricsPlugin.self).model)
      lyrics.refresh()
      try await waitUntil { lyrics.activeLine != nil }
    }

    func hideLyricsActivity() throws {
      try #require(plugin(LyricsPlugin.self).model).preferences.showsLiveActivity = false
    }

    /// A mouse, a keyboard that is nearly flat, a trackpad and AirPods that connect just now.
    func connectBluetoothAccessories() async throws {
      for (device, level) in [(BluetoothPeripheral.mouse, 82), (.keyboard, 15), (.trackpad, 64)] {
        bluetoothBattery.readings[device.address] = level
        bluetooth.connect(device)
      }
      bluetooth.connect(.airPods)
      await settle()
      // Past the brief connect activity, which would otherwise crowd the notch.
      await bluetoothClock.advance(by: 60)
    }

    func disconnectBluetoothAccessories() async {
      for device in [BluetoothPeripheral.mouse, .keyboard, .trackpad, .airPods] {
        bluetooth.disconnect(device)
      }
      await settle()
      await bluetoothClock.advance(by: 60)
    }

    /// Claude is close to its budget, Copilot and Codex are fine.
    func configureAIQuota() async throws {
      let model = try #require(plugin(AIQuotaPlugin.self).model)
      var configuration = AIQuotaConfiguration()
      configuration.claude.isEnabled = true
      configuration.claude.hasCredential = true
      configuration.claude.monthlyBudgetUSD = 100
      configuration.copilot.isEnabled = true
      configuration.copilot.hasCredential = true
      configuration.copilot.username = "octocat"
      configuration.copilot.monthlyAllowance = 10
      configuration.codex.isEnabled = true
      configuration.codex.logDirectory = "/tmp/codex-sessions"
      model.configuration = configuration
      try await waitUntil { model.states.values.filter { $0.reading != nil }.count == 3 }
    }

    func clearAIQuota() throws {
      try #require(plugin(AIQuotaPlugin.self).model).configuration = AIQuotaConfiguration()
    }

    /// The SSD of the baseline now arrives slowly, and the charger cannot keep up.
    func plugInSlowCable() async throws {
      hardware.charger = Fixture.underpowered
      hardware.emit(.powerSourceChanged)
      hardware.emit(.usbArrived(Fixture.usb(2, speed: .high)))
      // The plugin settles and confirms before it alerts, so the clock has to run on.
      for _ in 0..<3 {
        await settle()
        await hardwareClock.advance(by: 60)
      }
    }

    func dismissHardwareAlerts() throws {
      try #require(plugin(HardwareAlertsPlugin.self).model).dismissAll()
    }

    func connectWaveform() async throws {
      let model = try #require(plugin(AudioWaveformPlugin.self).model)
      model.connect()
      try await waitUntil { model.isConnected }
    }

    /// Presses Connect in Downloads while two files are coming in and one has just finished.
    func startDownloads() async throws {
      let now = Date()
      downloads.put(
        "Xcode_27_beta.xip.download", size: 4_600_000_000, expected: 9_400_000_000, directory: true,
        modified: now)
      downloads.put("Conference-Talk.mp4.crdownload", size: 310_000_000, modified: now)
      downloads.put("Design-Review.pdf.crdownload", size: 1_900_000, modified: now)
      let model = try downloadsModel()
      model.connect()
      try await waitUntil { model.downloads.count == 3 }
      downloads.rename("Design-Review.pdf.crdownload", to: "Design-Review.pdf")
      downloads.emit()
      try await waitUntil { model.downloads.count == 2 && !model.recent.isEmpty }
    }

    func finishDownloads() async throws {
      downloads.remove("Xcode_27_beta.xip.download")
      downloads.remove("Conference-Talk.mp4.crdownload")
      downloads.emit()
      let model = try downloadsModel()
      try await waitUntil { model.downloads.isEmpty }
      // A finished download keeps its activity for a few seconds; the next shot must not see it.
      model.clearRecent()
    }

    /// Presses Connect Calendar in the planner, which reads events once the view is on screen.
    func connectPlanner() async throws {
      let model = try #require(try plugin(TasksPlannerPlugin.self).model)
      model.connectCalendar()
      await settle()
    }

    private func downloadsModel() throws -> DownloadsModel {
      try #require(try plugin(DownloadsActivityPlugin.self).model)
    }

    /// Chooses a city and fetches its forecast, as if the widget had been open before.
    func showWeather() async throws {
      let model = try #require(try plugin(WeatherPlugin.self).model)
      model.choose(
        GeoPlace(
          id: 2_950_159, name: "Berlin", region: "Berlin", country: "Germany",
          latitude: 52.52, longitude: 13.41))
      let view = UUID()
      model.viewDidAppear(view)
      try await waitUntil { model.cache != nil }
    }

    private func plugin<Plugin: NotchPlugin>(_ type: Plugin.Type) throws -> Plugin {
      try #require(hub.plugins.activePlugin(type.manifest.id) as? Plugin)
    }

    // MARK: Plugins, in the order of the app

    private func registerEveryday() throws {
      let clock = clock
      let time = TimeSource(
        now: { clock.now }, sleep: { try await Task.sleep(for: .seconds($0)) })
      try hub.plugins.register(TimersPlugin.self) { TimersPlugin(time: time) }
      try hub.plugins.register(FileShelfPlugin.self) {
        FileShelfPlugin(
          services: FileShelfServices(
            archive: StalledArchive(), airDrop: FakeAirDrop(), workspace: FakeWorkspace()))
      }
      try hub.plugins.register(CalendarPlugin.self) {
        CalendarPlugin(
          source: Self.calendarSource(),
          environment: CalendarEnvironment(
            calendar: .current, now: time.now, sleep: time.sleep, open: { _ in }))
      }

      try hub.plugins.register(ClipboardOCRPlugin.self) {
        ClipboardOCRPlugin(services: Self.clipboardServices())
      }
      try hub.plugins.register(CameraMirrorPlugin.self) {
        CameraMirrorPlugin(source: MockCameraSource(access: .granted), open: { _ in })
      }
      let microphone = microphone
      try hub.plugins.register(MicMutePlugin.self) { MicMutePlugin(control: microphone) }
      let downloads = downloads
      try hub.plugins.register(DownloadsActivityPlugin.self) {
        DownloadsActivityPlugin(folder: downloads, clock: .system, open: { _ in }, reveal: { _ in })
      }
      try hub.plugins.register(WeatherPlugin.self) {
        WeatherPlugin(
          http: FakeWeatherHTTP(), locator: FakeLocationProvider(), clock: .system,
          environment: WeatherEnvironment(usesFahrenheit: { false }), open: { _ in })
      }
      let bookmarks = MemoryBookmarkStore()
      bookmarks.initial = BookmarkStoreLoad(library: bookmarkLibrary)
      try hub.plugins.register(BookmarksPlugin.self) {
        BookmarksPlugin(services: {
          BookmarksServices(
            store: bookmarks, automation: FakeBrowserAutomation(), opener: RecordingOpener(),
            now: { Date() }, makeID: { UUID() },
            sleep: { try await Task.sleep(for: .seconds($0)) })
        })
      }
      let taskStore = taskStore
      let plannerEvents = plannerEvents
      try hub.plugins.register(TasksPlannerPlugin.self) {
        TasksPlannerPlugin(
          makeStore: { taskStore }, source: plannerEvents, presenter: FakeQuickAddPresenter(),
          environment: PlannerEnvironment(
            calendar: { .current }, now: { Date() },
            sleep: { try await Task.sleep(for: .seconds($0)) },
            observeTimeChanges: { _ in try? await Task.sleep(for: .seconds(1_000_000)) },
            open: { _ in }))
      }
      try utilities.registerEveryday()
    }

    private func registerMedia() throws {
      let cover = try Self.coverPNG()
      let media = MediaCoordinator { _ in cover }
      self.media = media
      let youTubeBridge = youTubeBridge
      let spotify = FakePlayerBridge()
      spotify.isRunning = false
      let music = try Self.musicBridge()
      try hub.plugins.register(SpotifyPlugin.self) {
        SpotifyPlugin(media: media, clock: .system) { spotify }
      }
      try hub.plugins.register(AppleMusicPlugin.self) {
        AppleMusicPlugin(media: media, clock: .system) { music }
      }
      try hub.plugins.register(YouTubeMusicPlugin.self) {
        YouTubeMusicPlugin(
          media: media, clock: .system, makeBridge: { youTubeBridge },
          makeTransport: { ProcessMediaRemoteAdapterTransport() })
      }
      let lyricsTransport = lyricsTransport
      try hub.plugins.register(LyricsPlugin.self) {
        LyricsPlugin(
          media: media, transport: lyricsTransport, cacheDirectory: nil, clock: .system)
      }
      try hub.plugins.register(AudioOutputPlugin.self) {
        AudioOutputPlugin(provider: FakeAudioOutputProvider(state: .typical))
      }
      try hub.plugins.register(AudioWaveformPlugin.self) {
        AudioWaveformPlugin(
          media: media,
          services: WaveformServices(
            makeBackend: { DemoTapBackend() }, access: DemoCaptureAccess(), routes: DemoRoutes(),
            open: { _ in }, buildIdentity: "demo"),
          clock: .system)
      }
      try utilities.registerMedia(media: media)
    }

    private func registerDeveloper() throws {
      let devHub = DevHub()
      let account = KeychainItem(
        service: "dev.notchhub.jira", account: "me@example.com@example.atlassian.net")
      try hub.plugins.register(JiraPlugin.self) {
        JiraPlugin(
          hub: devHub, keychain: InMemoryKeychain([account: "demo"]),
          http: StubHTTPClient { _ in .init(body: Self.tickets) })
      }
      try hub.plugins.register(WorktreeOpenSpecPlugin.self) { [repository] in
        WorktreeOpenSpecPlugin(
          hub: devHub, processes: repository.processes, tools: repository.tools)
      }
      try hub.plugins.register(AIAgentsPlugin.self) {
        AIAgentsPlugin(hub: devHub) { _, _ in ScriptedAgent(behavior: Self.work) }
      }
      let token = PRMonitorModel.keychainItem
      try hub.plugins.register(GitPRMonitorPlugin.self) {
        GitPRMonitorPlugin(
          keychain: InMemoryKeychain([token: "demo"]),
          makeProvider: { _, _ in DemoPullRequests() }, clock: .system, opener: { _ in })
      }
      let quotaKeychain = InMemoryKeychain(
        Dictionary(
          uniqueKeysWithValues: [QuotaProviderID.claude, .copilot].map {
            (AIQuotaModel.keychainItem(for: $0)!, "demo")
          }))
      try hub.plugins.register(AIQuotaPlugin.self) {
        AIQuotaPlugin(
          keychain: quotaKeychain, makeProvider: { id, _, _ in Self.quota(for: id) },
          clock: .system)
      }
      try utilities.registerDeveloper()
    }

    private func registerSystem() throws {
      try hub.plugins.register(SystemHUDPlugin.self) {
        SystemHUDPlugin(provider: DemoSystemHUD(), time: .system)
      }
      try hub.plugins.register(KeepAwakePlugin.self) {
        KeepAwakePlugin(driver: DemoSleepAssertionDriver(), time: .system)
      }
      try hub.plugins.register(BatteryPlugin.self) { BatteryPlugin(provider: DemoBattery()) }
      let bluetooth = bluetooth
      let bluetoothBattery = bluetoothBattery
      let bluetoothClock = bluetoothClock
      try hub.plugins.register(BluetoothBatteryPlugin.self) {
        BluetoothBatteryPlugin(
          source: bluetooth, battery: bluetoothBattery,
          clock: BluetoothClock(
            now: { bluetoothClock.now }, sleep: { try await bluetoothClock.sleep($0) }),
          open: { _ in })
      }
      try hub.plugins.register(SystemMonitorPlugin.self) {
        SystemMonitorPlugin(provider: DemoMetrics(), clock: demoMonitorClock())
      }
      hardware.attached = [Fixture.usb(1, speed: .superSpeed)]
      let hardware = hardware
      let hardwareClock = hardwareClock
      try hub.plugins.register(HardwareAlertsPlugin.self) {
        HardwareAlertsPlugin(source: hardware, clock: hardwareClock.alertClock)
      }
      try utilities.registerSystem()
    }

    // MARK: The outside world

    private nonisolated static func quota(for id: QuotaProviderID) -> (any QuotaProvider)? {
      switch id {
      case .claude:
        DemoQuotaProvider(id: id, windows: [("Monthly budget", 86, 9 * 24)])
      case .copilot:
        DemoQuotaProvider(id: id, windows: [("Premium requests", 41, 9 * 24)])
      case .codex:
        DemoQuotaProvider(id: id, windows: [("5 hours", 23, 3), ("Weekly", 58, 4 * 24)])
      default:
        nil
      }
    }

    /// Clipboard history of a day of work. The pasteboard itself is empty and never read.
    private static func clipboardServices() -> ClipboardServices {
      let now = Date()
      let thumbnail = (try? coverPNG()) ?? Data()
      func item(_ content: ClipboardContent, minutes: Double, pinned: Bool = false, app: String)
        -> ClipboardItem
      {
        ClipboardItem(
          content: content, contentHash: UUID().uuidString,
          capturedAt: now.addingTimeInterval(-minutes * 60), isPinned: pinned,
          sourceAppBundleID: app)
      }
      let scan = ClipboardImageInfo(
        width: 1_284, height: 862, byteCount: 412_000, thumbnailPNG: thumbnail,
        ocrText: "Invoice 2026/12/0417\nTotal due: 1 249,00 PLN\nPayment by 2027-01-15")
      let storage = InMemoryClipboardStorage(items: [
        item(.text("brew install --cask notch-hub"), minutes: 2, app: "com.apple.Terminal"),
        item(
          .link(URL(string: "https://github.com/acme/mobile-app/pull/482")!), minutes: 9,
          app: "com.apple.Safari"),
        item(.image(scan), minutes: 17, app: "com.apple.screencaptureui"),
        item(
          .text("Ship the passkey flow behind a flag, then enable it for 10% of users."),
          minutes: 48, pinned: true, app: "com.apple.Notes"),
      ])
      return makeFakeClipboardServices(storage: storage).services
    }

    private static func calendarSource() -> MockCalendarSource {
      let source = MockCalendarSource(access: .granted)
      let start = Date().addingTimeInterval(9 * 60)
      source.snapshot = CalendarSnapshot(
        calendars: [CalendarInfo(id: "work", title: "Work", account: "iCloud", color: nil)],
        events: [
          CalendarEvent(
            seriesID: "review", title: "Design Review", calendarID: "work",
            start: start, end: start.addingTimeInterval(45 * 60),
            link: MeetingLinkParser.link(location: "https://meet.google.com/abc-defg-hij"))
        ]
          + [
            ("Sprint planning", 95, 45, "https://zoom.us/j/123456789"),
            ("1:1 with Maria", 160, 30, "https://teams.microsoft.com/l/meetup-join/demo"),
          ].compactMap { title, minutes, length, link in
            // Past midnight an event would belong to tomorrow's list, not to the day shown.
            let begins = start.addingTimeInterval(Double(minutes) * 60)
            let ends = begins.addingTimeInterval(Double(length) * 60)
            guard Calendar.current.isDate(ends, inSameDayAs: start) else { return nil }
            return CalendarEvent(
              seriesID: title, title: title, calendarID: "work", start: begins, end: ends,
              link: MeetingLinkParser.link(location: link))
          })
      return source
    }

    private static func musicBridge() throws -> FakePlayerBridge {
      let bridge = FakePlayerBridge()
      bridge.stateOutput = FakePlayerBridge.state(
        "playing", title: "Midnight Swift", artist: "The Concurrency", album: "Structured Tasks",
        duration: 227_000, position: 84_000, artwork: PlayerReading.embeddedArtwork)
      let data = try coverPNG()
      bridge.artworkOutput = "«data tdta\(data.map { String(format: "%02X", $0) }.joined())»"
      return bridge
    }

    private static func coverPNG() throws -> Data {
      let renderer = ImageRenderer(content: DemoCover())
      let cover = try #require(renderer.cgImage)
      return try #require(
        NSBitmapImageRep(cgImage: cover).representation(using: .png, properties: [:]))
    }

    private nonisolated static let tickets = """
      {"isLast": true, "issues": [
        {"key": "APP-128", "fields": {
          "summary": "Add passkey sign-in to onboarding", "status": {"name": "In Progress"}}},
        {"key": "APP-131", "fields": {
          "summary": "Speed up cold start on older Macs", "status": {"name": "In Progress"}}},
        {"key": "APP-134", "fields": {
          "summary": "Fix time zone drift in recurring events", "status": {"name": "To Do"}}},
        {"key": "APP-137", "fields": {
          "summary": "Export weekly reports as CSV", "status": {"name": "To Do"}}},
        {"key": "APP-140", "fields": {
          "summary": "Localize the settings window", "status": {"name": "Backlog"}}}
      ]}
      """

    /// Proposes like a real agent, by writing files. Never finishes applying.
    private nonisolated static func work(
      on run: AgentRun, emit: ScriptedAgent.Emit
    ) async throws {
      emit(.started(sessionID: "demo"))
      if run.prompt.hasPrefix("/openspec-apply-change") {
        emit(.message("Implementing the reviewed proposal."))
        emit(.toolUse(name: "Edit", summary: "Sources/Onboarding/PasskeyView.swift"))
        emit(.usage(TokenUsage(input: 41_200, output: 6_350)))
        try await Task.sleep(for: .seconds(3600))
      } else {
        let change = run.directory.appending(path: "openspec/changes/demo")
        try FileManager.default.createDirectory(at: change, withIntermediateDirectories: true)
        try Data("# Why".utf8).write(to: change.appending(path: "proposal.md"))
        try Data("- [ ] Implement".utf8).write(to: change.appending(path: "tasks.md"))
      }
    }
  }

  /// Chrome with one YouTube Music tab, or without one.
  @MainActor
  private final class DemoYouTubeMusicBridge: YouTubeMusicBridge {
    var isPlaying = false

    func runningBrowsers() -> [YouTubeMusicBrowser] { [.chrome] }
    func startObserving(_ onEvent: @escaping @MainActor (YouTubeMusicBrowserEvent) -> Void) {}
    func stopObserving() {}

    func automationAccess(
      for browser: YouTubeMusicBrowser, askingUser: Bool
    ) async -> AutomationAccess {
      .granted
    }

    func run(_ script: YouTubeMusicCommandScript) async throws -> String {
      guard isPlaying else { return #"{"status":"noTab"}"# }
      return """
        {"status":"playing","title":"Neon Lullaby","artist":"Swift Tides","album":"Async Dreams",\
        "videoId":"demo","duration":212,"elapsed":71,\
        "artworkURL":"https://lh3.googleusercontent.com/demo"}
        """
    }

    func openYouTubeMusic(in browser: YouTubeMusicBrowser?) async throws {}
  }

  /// The system clock, moved so that a timer can start in the past.
  @MainActor
  private final class OffsetClock {
    var offset: TimeInterval = 0
    var now: Date { Date().addingTimeInterval(offset) }
  }

  /// Cover of an album that does not exist.
  private struct DemoCover: View {
    var body: some View {
      ZStack {
        LinearGradient(
          colors: [.indigo, .purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
        Circle()
          .fill(LinearGradient(colors: [.yellow, .pink], startPoint: .top, endPoint: .bottom))
          .frame(width: 150)
        VStack(spacing: 9) {
          ForEach(1..<7) { Rectangle().frame(height: CGFloat($0) * 2) }
        }
        .foregroundStyle(.indigo)
        .offset(y: 70)
      }
      .frame(width: 300, height: 300)
      .clipped()
    }
  }
#endif
