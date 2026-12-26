#if os(macOS)
  import AppKit
  import DevHubCore
  import NotchPluginSDK
  import SwiftUI
  import Testing

  @testable import NotchCore
  @testable import PluginAIAgents
  @testable import PluginAppleMusic
  @testable import PluginCalendar
  @testable import PluginFileShelf
  @testable import PluginJira
  @testable import PluginMediaCore
  @testable import PluginSpotify
  @testable import PluginTimers
  @testable import PluginYouTubeMusic
  @testable import PluginWorktreeOpenSpec

  /// Every built-in plugin with invented data. The plugins are the real ones; only the outside
  /// world behind them (calendar, player, Jira, agent) is replaced.
  @MainActor
  final class DemoHub {
    let hub = NotchHub(store: InMemoryStore())

    private let clock = OffsetClock()
    private let youTubeBridge = DemoYouTubeMusicBridge()
    private var media: MediaCoordinator?
    private let repository: TemporaryRepository

    init() async throws {
      repository = try await TemporaryRepository()
      try repository.installOpenSpec()
      try registerEverydayPlugins()
      try registerDevHub()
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

    private func plugin<Plugin: NotchPlugin>(_ type: Plugin.Type) throws -> Plugin {
      try #require(hub.plugins.activePlugin(type.manifest.id) as? Plugin)
    }

    // MARK: Plugins, in the order of the app

    private func registerEverydayPlugins() throws {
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
    }

    private func registerDevHub() throws {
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
    }

    // MARK: The outside world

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
        ])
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
