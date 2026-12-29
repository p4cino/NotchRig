#if os(macOS)
  import DevHubCore
  import Foundation
  import PluginMediaCore

  @testable import PluginBattery
  @testable import PluginGitPRMonitor
  @testable import PluginKeepAwake
  @testable import PluginLyrics
  @testable import PluginSystemHUD

  // The outside world of the plugins that talk to the hardware or to the network: power, sleep,
  // volume and brightness, GitHub and LRCLIB. Nothing here touches the real Mac.

  /// A laptop at 78 % on battery. Nothing in it asks for attention, so no activity is shown.
  @MainActor
  final class DemoBattery: BatteryProvider {
    func readSnapshot() -> BatterySnapshot {
      BatterySnapshot(
        hasBattery: true, percentage: 78, powerSource: .battery, chargeState: .onBattery,
        isLowPowerMode: false, timeRemainingMinutes: 6 * 60 + 12, watts: nil)
    }

    func startObserving(_ onChange: @escaping @MainActor () -> Void) {}
    func stopObserving() {}
  }

  /// Holds a "sleep assertion" without telling the system anything.
  @MainActor
  final class DemoSleepAssertionDriver: SleepAssertionDriver {
    func acquire(mode: KeepAwakeMode, reason: String) throws -> any SleepAssertionToken {
      DemoSleepAssertionToken()
    }
  }

  @MainActor
  private final class DemoSleepAssertionToken: SleepAssertionToken {
    func release() {}
  }

  /// Volume, brightness and keyboard backlight that nobody can change.
  @MainActor
  final class DemoSystemHUD: SystemHUDProvider {
    private var states: [SystemHUDChannel: ChannelState] = [
      .volume: ChannelState(level: 0.62),
      .displayBrightness: ChannelState(level: 0.8),
      .keyboardBacklight: ChannelState(level: 0.4),
    ]

    func readAll() -> [SystemHUDChannel: ChannelState] { states }
    func startObserving(_ onReading: @escaping @MainActor (SystemHUDReading) -> Void) {}
    func stopObserving() {}

    func setLevel(_ level: Double, for channel: SystemHUDChannel) -> Bool {
      states[channel]?.level = level
      return true
    }

    func setMuted(_ muted: Bool, for channel: SystemHUDChannel) -> Bool {
      states[channel]?.isMuted = muted
      return true
    }
  }

  /// Four pull requests of an invented team: two of them the user's own, two waiting for a review.
  struct DemoPullRequests: PullRequestProvider {
    func fetchSnapshot(now: Date) async throws -> PullRequestSnapshot {
      func request(
        _ repository: String, _ number: Int, _ title: String, by author: String,
        role: PullRequestRole, ci: CIState, isDraft: Bool = false, hasConflicts: Bool = false,
        minutesAgo: Double
      ) -> PullRequest {
        PullRequest(
          ref: PullRequestRef(owner: "acme", repository: repository, number: number),
          title: title, author: author,
          url: URL(string: "https://github.com/acme/\(repository)/pull/\(number)")!,
          isDraft: isDraft, role: role, ci: ci, hasConflicts: hasConflicts,
          updatedAt: now.addingTimeInterval(-minutesAgo * 60))
      }
      return PullRequestSnapshot(
        authored: [
          request(
            "mobile-app", 482, "Add passkey sign-in to onboarding", by: "me",
            role: .authored, ci: .failing, minutesAgo: 6),
          request(
            "mobile-app", 477, "Speed up cold start on older Macs", by: "me",
            role: .authored, ci: .passing, minutesAgo: 95),
          request(
            "web-dashboard", 1203, "Export weekly reports as CSV", by: "me",
            role: .authored, ci: .pending, isDraft: true, minutesAgo: 25),
        ],
        reviewRequests: [
          request(
            "mobile-app", 480, "Fix time zone drift in recurring events", by: "maria",
            role: .reviewRequested, ci: .passing, minutesAgo: 40),
          request(
            "web-dashboard", 1198, "Localize the settings window", by: "tomek",
            role: .reviewRequested, ci: .pending, minutesAgo: 180),
        ],
        fetchedAt: now,
        rateLimit: nil)
    }
  }

  /// LRCLIB that knows one song, once it is switched on.
  final class DemoLyricsTransport: LyricsHTTPTransport {
    private let isAvailable = Locked(false)

    func makeAvailable() { isAvailable.set(true) }

    func get(_ url: URL, headers: [String: String]) async throws -> LyricsHTTPResponse {
      guard isAvailable.value else { return LyricsHTTPResponse(statusCode: 404, data: Data()) }
      let record: [String: Any] = [
        "id": 1, "trackName": "Midnight Swift", "artistName": "The Concurrency",
        "albumName": "Structured Tasks", "duration": 227, "instrumental": false,
        "plainLyrics": Self.lines.map(\.text).joined(separator: "\n"),
        "syncedLyrics": Self.lines.map { "[\(Self.stamp($0.second))] \($0.text)" }
          .joined(separator: "\n"),
      ]
      let data = try JSONSerialization.data(withJSONObject: record)
      return LyricsHTTPResponse(statusCode: 200, data: data)
    }

    /// One line every six seconds, from the start of the song, so that the lyrics line up
    /// whatever time the screenshot is taken.
    private static let lines: [(second: Int, text: String)] = {
      let text = [
        "Midnight hums in a quiet build",
        "Every task awaits its turn",
        "Threads are sleeping, nothing spills",
        "Actors keep the state in line",
        "Swift as light across the wire",
        "Nothing races, nothing tears",
        "We are structured, we are free",
        "Let the compiler hold the key",
        "Cancel what we do not need",
        "Await the sun, await the sea",
        "Sendable hearts and silent queues",
        "Glass and chrome and neon blue",
        "Round the notch the lights go slow",
        "Wherever the music wants to go",
        "Midnight Swift, carry me home",
        "Strict and safe, and never alone",
        "Hold the line, the tempo's right",
        "Dancing through the starlit night",
        "One more chorus, one more time",
        "Every beat is perfectly in line",
      ]
      return text.enumerated().map { (second: 60 + $0.offset * 6, text: $0.element) }
    }()

    private static func stamp(_ second: Int) -> String {
      String(format: "%02d:%02d.00", second / 60, second % 60)
    }
  }

  /// The files of a working day, empty but with the right names, in a folder that lives as long as
  /// the process.
  @MainActor
  final class DemoDocuments {
    private let folder = FileManager.default.temporaryDirectory
      .appending(path: "NotchHubDemo-\(UUID().uuidString)", directoryHint: .isDirectory)

    func files() throws -> [URL] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let files: [(name: String, bytes: UInt64)] = [
        ("Q4 report.pdf", 2_400_000), ("Hero banner.png", 860_000),
        ("Sprint notes.md", 4_200), ("Budget 2027.xlsx", 312_000),
      ]
      return try files.map { name, bytes in
        let file = folder.appending(path: name)
        try Data(name.utf8).write(to: file)
        // Sparse: the size is real, the disk is not used.
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: bytes)
        return file
      }
    }

    deinit {
      try? FileManager.default.removeItem(at: folder)
    }
  }

  /// A value that a nonisolated transport and the main actor both touch.
  private final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
      lock.withLock { stored }
    }

    func set(_ value: Value) {
      lock.withLock { stored = value }
    }
  }
#endif
