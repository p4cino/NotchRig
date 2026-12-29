#if os(macOS)
  import DevHubTestSupport
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import PluginKeychain
  import PluginMediaCore
  import Testing

  @testable import PluginDisks
  @testable import PluginLauncher
  @testable import PluginMeetingStatus
  @testable import PluginSlack
  @testable import PluginSpotify

  /// The plugins that came after the first screenshots: Launcher, Meeting Status, Slack, Disks and
  /// the Spotify queue. Like the rest of the demo, they are the real plugins with the fakes of
  /// their own tests behind them, so no drive, call, Slack workspace, Spotify account or file
  /// search is touched.
  @MainActor
  final class DemoTools {
    private let hub: NotchHub
    private let store: InMemoryStore

    // Disks
    private let disksSource = DisksFakeSource()
    private let disksEjector = DisksFakeEjector()

    // Meeting Status
    private let callSource = MeetingStatusFakeSource()
    /// Starts a week ago, because the history of the chart is replayed on it.
    private let callTime = MeetingStatusFakeClock(now: Date().addingTimeInterval(-7 * 86_400))
    private var hasCallHistory = false

    // Slack
    private let slackService = SlackFakeService(mentions: DemoTools.slackMentions(now: Date()))
    private let slackTime = TestClock()

    // Launcher
    private let launcherSnippets = FakeSnippetStore()
    private let launcherApplications = FakeApplicationIndexProvider()
    private let launcherFiles = FakeFileSearchProvider()

    // Spotify
    private let spotifyBridge = FakePlayerBridge()
    private let spotifyHTTP = SpotifyFakeHTTP()
    private let spotifyKeychain = SpotifyFakeKeychain()
    private let spotifyListener = SpotifyFakeListener()
    private let spotifyOpened = SpotifyOpenedURLs()
    private var media: MediaCoordinator?

    init(hub: NotchHub, store: InMemoryStore) {
      self.hub = hub
      self.store = store
    }

    // MARK: Registration, in the order of the app

    /// Launcher, Meeting Status and Slack, which follow the plugins of `DemoUtilities`.
    func registerEveryday() throws {
      let first = hub.plugins.entries.count
      launcherSnippets.initialLoad = SnippetStoreLoad(library: Self.snippets())
      launcherApplications.apps = Self.applications
      let snippets = launcherSnippets
      let applications = launcherApplications
      let files = launcherFiles
      try hub.plugins.register(LauncherPlugin.self) {
        LauncherPlugin(services: {
          LauncherServices(
            snippetStore: snippets, applicationIndex: applications, fileSearch: files,
            opener: FakeLauncherOpener(), presenter: FakeLauncherPresenter(),
            hotkeyRegistrar: FakeLauncherHotkeyRegistrar(), now: { Date() },
            makeID: { UUID() })
        })
      }

      let source = callSource
      let time = callTime
      let callClock = MeetingStatusClock(
        now: { time.now }, calendar: { Calendar.current }, sleep: time.clock.sleep)
      try hub.plugins.register(MeetingStatusPlugin.self) {
        MeetingStatusPlugin(source: source, clock: callClock)
      }

      // A token and an hour of unread mentions, as a workspace the user connected earlier.
      var configuration = SlackConfiguration()
      configuration.hasToken = true
      try store.setValue(configuration, forKey: SlackFixture.configurationKey)
      try store.setValue(
        SlackSeenState(timestamp: Date().addingTimeInterval(-2 * 3_600).timeIntervalSince1970),
        forKey: SlackFixture.seenKey)
      slackService.set {
        $0.names = [
          "U2": "Maria Kowalska", "U3": "Tom Nowak", "U4": "Anna Wiśniewska", "U5": "Jonas Berg",
        ]
      }
      let keychain = InMemoryKeychain([SlackModel.keychainItem: slackToken])
      let service = slackService
      let slackTime = slackTime
      let clock = SlackClock(now: { Date() }, sleep: { try await slackTime.sleep($0) })
      try hub.plugins.register(SlackPlugin.self) {
        SlackPlugin(keychain: keychain, service: service, clock: clock, isInCall: { nil })
      }
      for entry in hub.plugins.entries[first...] where !hub.plugins.isEnabled(entry.id) {
        hub.plugins.setEnabled(true, for: entry.id)
      }
    }

    /// Disks, the last plugin of the group.
    func registerSystem() throws {
      let first = hub.plugins.entries.count
      disksSource.volumes = [.backup, .stick, .sdCard]
      let source = disksSource
      let ejector = disksEjector
      try hub.plugins.register(DisksPlugin.self) {
        DisksPlugin(source: source, ejector: ejector, clock: .system)
      }
      for entry in hub.plugins.entries[first...] where !hub.plugins.isEnabled(entry.id) {
        hub.plugins.setEnabled(true, for: entry.id)
      }
    }

    /// Spotify, with a queue the user has signed in to read. It replaces the idle player that
    /// the Apple Music demo used to sit beside.
    func registerSpotify(media: MediaCoordinator) throws {
      self.media = media
      spotifyBridge.isRunning = false
      store.setData(
        try JSONEncoder().encode(spotifyTestClientID),
        forKey: "plugin.\(SpotifyPlugin.manifest.id).clientID")
      let services = SpotifyServices(
        http: spotifyHTTP, keychain: spotifyKeychain, listener: spotifyListener,
        random: SpotifyFakeRandom(), sha256: { _ in Data(repeating: 7, count: 32) },
        openURL: { [spotifyOpened] in spotifyOpened.open($0) })
      let bridge = spotifyBridge
      try hub.plugins.register(SpotifyPlugin.self) {
        SpotifyPlugin(media: media, clock: .system, services: services) { bridge }
      }
    }

    // MARK: Models

    func disksModel() throws -> DisksModel {
      try #require(try plugin(DisksPlugin.self).model)
    }

    func meetingModel() throws -> MeetingStatusModel {
      try #require(try plugin(MeetingStatusPlugin.self).model)
    }

    func slackModel() throws -> SlackModel {
      try #require(try plugin(SlackPlugin.self).model)
    }

    func launcherModel() throws -> LauncherModel {
      try #require(try plugin(LauncherPlugin.self).model)
    }

    func spotifyQueue() throws -> SpotifyQueueModel {
      try #require(try plugin(SpotifyPlugin.self).queue)
    }

    // MARK: Meeting Status

    /// A Zoom call that began twelve minutes ago, with a week of earlier calls behind it.
    func startMeetingCall() async throws {
      try await recordCallHistory()
      callTime.setNow(Date().addingTimeInterval(-(12 * 60 + 3)))
      callSource.set(microphone: true, camera: true, app: "Zoom")
      // One jump past the three seconds that confirm a call and the twelve minutes after them.
      await callTime.advance(by: 3 + 12 * 60)
      try #require(try meetingModel().isInCall)
    }

    /// Hangs up. The Live Activity of the call ends once the grace period has passed.
    func endMeetingCall() async throws {
      callSource.set()
      await callTime.advance(by: 9)
      try #require(!(try meetingModel().isInCall))
    }

    /// Calls of six earlier days, and one earlier today if the day is old enough to hold it,
    /// each on the clock of its own day.
    private func recordCallHistory() async throws {
      guard !hasCallHistory else { return }
      hasCallHistory = true
      let calendar = Calendar.current
      let now = Date()
      let today = calendar.startOfDay(for: now)
      for (offset, minutes) in [(6, 42), (5, 75), (4, 0), (3, 95), (2, 28), (1, 61)]
      where minutes > 0 {
        let day = try #require(calendar.date(byAdding: .day, value: -offset, to: today))
        let start = try #require(calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day))
        await call(from: start, minutes: minutes)
      }
      if now.timeIntervalSince(today) > 3 * 3_600 {
        await call(from: now.addingTimeInterval(-90 * 60), minutes: 25)
      }
    }

    private func call(from start: Date, minutes: Int) async {
      callTime.setNow(start)
      callSource.set(microphone: true, app: "Zoom")
      await callTime.advance(by: 3 + TimeInterval(minutes) * 60)
      callSource.set()
      await callTime.advance(by: 9)
    }

    // MARK: Slack

    /// Opens the tab: the mentions are read, and the names of their authors are looked up.
    func showSlackMentions() async throws {
      let model = try slackModel()
      model.tabDidAppear()
      try await waitUntil {
        model.mentions.count == Self.slackMentionCount
          && model.mentions.allSatisfy { model.authorName(of: $0) != $0.authorHandle }
      }
    }

    static let slackMentionCount = 4

    private nonisolated static func slackMentions(now: Date) -> [SlackMention] {
      let epoch = now.timeIntervalSince1970
      func mention(
        _ id: Int, _ kind: SlackMention.Kind, channel: String = "", author: String,
        handle: String, minutesAgo: Double, _ text: String
      ) -> SlackMention {
        SlackMention(
          id: "C1:\(id)", kind: kind, channelName: channel, authorID: author, authorHandle: handle,
          preview: text, timestamp: epoch - minutesAgo * 60, permalink: nil)
      }
      return [
        mention(
          1, .channel, channel: "design-reviews", author: "U2", handle: "maria.k", minutesAgo: 4,
          "Can you take another look at the onboarding mocks before the 3 pm review?"),
        mention(
          2, .directMessage, author: "U3", handle: "tom.nowak", minutesAgo: 22,
          "Pushed the fix for the passkey crash, could you approve the PR when you have a minute?"),
        mention(
          3, .channel, channel: "ios-team", author: "U5", handle: "jonas", minutesAgo: 55,
          "TestFlight build 482 is live. Please smoke-test the notch animations on the 14-inch "
            + "models and on the external display, and report anything that flickers or drops "
            + "frames, with the macOS version and a short screen recording if you can."),
        mention(
          4, .groupMessage, author: "U4", handle: "anna.w", minutesAgo: 170,
          "Lunch at 12:30? We are booking the place by the river."),
      ]
    }

    // MARK: Launcher

    /// "not" typed into the search: an app, a snippet, a System Settings pane and two files.
    func showLauncherResults() async throws {
      let model = try launcherModel()
      model.query = "not"
      try await waitUntil { model.hasLoadedApplications }
      let generation = try #require(launcherFiles.startedQueries.last?.generation)
      launcherFiles.emitResults(Self.files, generation: generation, isFinal: true)
      try #require(!model.results.isEmpty)
    }

    func clearLauncher() throws {
      try launcherModel().query = ""
    }

    private static let applications = [
      LauncherApplication(name: "Notes", path: "/System/Applications/Notes.app"),
      LauncherApplication(name: "Notch Hub", path: "/Applications/Notch Hub.app"),
      LauncherApplication(name: "Safari", path: "/Applications/Safari.app"),
      LauncherApplication(name: "Mail", path: "/System/Applications/Mail.app"),
      LauncherApplication(name: "Xcode", path: "/Applications/Xcode.app"),
    ]

    private static let files = [
      LauncherFileMatch(
        name: "Notion-Roadmap-2027.pdf", path: "/Users/demo/Documents/Notion-Roadmap-2027.pdf"),
      LauncherFileMatch(
        name: "notes-design-review.md",
        path: "/Users/demo/Projects/notch-hub/notes-design-review.md"
      ),
    ]

    private static func snippets() -> LauncherSnippetLibrary {
      let created = Date().addingTimeInterval(-14 * 86_400)
      return LauncherSnippetLibrary(sanitizing: [
        LauncherSnippet(
          id: UUID(), title: "Notes for the stand-up", keyword: "standup",
          body: "Yesterday: \nToday: \nBlocked by: ", createdAt: created, updatedAt: created),
        LauncherSnippet(
          id: UUID(), title: "Out of office", keyword: "ooo",
          body: "Thanks for your message. I am out of office until Monday.", createdAt: created,
          updatedAt: created),
      ])
    }

    // MARK: Spotify

    /// A track playing in Spotify, signed in, with the next five in the queue on screen.
    func playSpotify() async throws {
      let media = try #require(media)
      let source = SpotifyFixture.source
      spotifyBridge.isRunning = true
      let queue = try spotifyQueue()
      if queue.connection != .connected {
        await spotifyHTTP.enqueue("/api/token", json: spotifyTokenJSON())
        queue.connect()
        await settle()
        let state = try #require(spotifyOpened.state)
        try #require(spotifyListener.session).deliver("code=the-code&state=\(state)")
        try await waitUntil { queue.connection == .connected }
      }
      await spotifyHTTP.enqueue("/v1/me/player/queue", json: Self.spotifyQueue)
      let id = "spotify:track:6rqhFgbbKwnb9MLmUQDhG6"
      spotifyBridge.stateOutput = FakePlayerBridge.state(
        "playing", id: id, title: "Paper Planes", artist: "Lena Hart", album: "Slow Light",
        duration: 214_000, position: 71_000, artwork: "https://i.scdn.co/image/demo")
      spotifyBridge.notify([
        "Player State": "Playing", "Track ID": id, "Name": "Paper Planes",
        "Artist": "Lena Hart", "Album": "Slow Light", "Duration": "214000",
        "Playback Position": "71",
      ])
      media.setQueueVisible(true, for: source)
      try await waitUntil { media.session(source)?.upNext.count == Self.queuedTracks.count }
    }

    /// Spotify quits, which ends its Live Activity and leaves Apple Music as the active player.
    func stopSpotify() throws {
      let media = try #require(media)
      media.setQueueVisible(false, for: SpotifyFixture.source)
      spotifyBridge.quit()
    }

    private static let queuedTracks = [
      ("Glass Houses", "The Parallels"), ("Night Shift", "Mono Bloom"),
      ("Low Tide", "Lena Hart"), ("Static Hearts", "Oslo Drive"),
      ("Wide Awake", "The Parallels"),
    ]

    private static var spotifyQueue: String {
      let items = queuedTracks.enumerated().map { index, track in
        """
        {"type":"track","uri":"spotify:track:\(String(format: "%022d", index))",\
        "name":"\(track.0)","artists":[{"name":"\(track.1)"}],"album":{"name":"Demo"},\
        "duration_ms":190000}
        """
      }
      return "{\"currently_playing\":null,\"queue\":[\(items.joined(separator: ","))]}"
    }

    private func plugin<Plugin: NotchPlugin>(_ type: Plugin.Type) throws -> Plugin {
      try #require(hub.plugins.activePlugin(type.manifest.id) as? Plugin)
    }
  }
#endif
