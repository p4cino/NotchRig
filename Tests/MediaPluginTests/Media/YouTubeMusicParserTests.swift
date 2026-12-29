import Foundation
import NotchTestSupport
import ProcessSpawn
import Testing

@testable import PluginMediaCore
@testable import PluginYouTubeMusic

#if os(macOS)
  import AppKit
#endif

struct YouTubeMusicParserTests {
  private let source = MediaSource.ID("youtube-music")
  private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

  // MARK: JSON parsing

  @Test func parsesFullPlayingPayload() throws {
    let json = """
      {
        "status": "playing",
        "title": "Midnight City",
        "artist": "M83",
        "album": "Hurry Up, We're Dreaming",
        "byline": "Ignored • Ignored",
        "videoId": "dX3k_QDnzHE",
        "duration": 243.5,
        "elapsed": 61.2,
        "artworkURL": "https://lh3.googleusercontent.com/cover.jpg",
        "playbackRate": 1.25
      }
      """
    let reading = try #require(YouTubeMusicParser.parse(json))
    #expect(reading.status == .playing)
    #expect(
      reading.track
        == MediaTrack(
          id: "ytm:dX3k_QDnzHE",
          title: "Midnight City",
          artist: "M83",
          album: "Hurry Up, We're Dreaming",
          duration: 243.5
        )
    )
    #expect(reading.elapsed == 61.2)
    #expect(reading.playbackRate == 1.25)
    #expect(
      reading.artwork
        == .url(try #require(URL(string: "https://lh3.googleusercontent.com/cover.jpg"))))
  }

  @Test func derivesArtistAndAlbumFromBylineFallback() throws {
    let json = """
      {
        "status": "paused",
        "title": "Solaris",
        "artist": "",
        "album": " ",
        "byline": " Artist Name  •  Album Name  •  2026 ",
        "duration": 180,
        "elapsed": 12
      }
      """
    let reading = try #require(YouTubeMusicParser.parse(json))
    #expect(reading.status == .paused)
    #expect(reading.track?.artist == "Artist Name")
    #expect(reading.track?.album == "Album Name")
    #expect(
      reading.track?.id
        == MediaTrack(title: "Solaris", artist: "Artist Name", album: "Album Name").id)
  }

  @Test(arguments: ["noTab", "idle"])
  func clearsMetadataForNoTabAndIdle(status: String) throws {
    let json = """
      {"status":"\(status)","title":"Ignored","elapsed":15,"artworkURL":"https://example.com/a.png"}
      """
    let reading = try #require(YouTubeMusicParser.parse(json))
    #expect(reading.status.rawValue == status)
    #expect(reading.track == nil)
    #expect(reading.elapsed == nil)
    #expect(reading.artwork == nil)
  }

  @Test func handlesLiveStreamWithoutDuration() throws {
    let json = """
      {"status":"playing","title":"Lofi Radio","artist":"Lofi Girl","duration":null,"elapsed":42.5}
      """
    let reading = try #require(YouTubeMusicParser.parse(json))
    let snapshot = try #require(
      YouTubeMusicParser.snapshot(from: reading, previous: nil, source: source, at: baseDate))
    #expect(snapshot.track.duration == nil)
    #expect(snapshot.elapsed(at: baseDate) == 42.5)
    #expect(snapshot.startDate == baseDate.addingTimeInterval(-42.5))
    #expect(snapshot.playbackInterval == nil)
  }

  @Test(arguments: [
    "http://lh3.googleusercontent.com/insecure.jpg",
    "file:///etc/passwd",
    "javascript:alert(1)",
    "data:image/png;base64,AAAA",
    "https:///missing-host.jpg",
  ])
  func rejectsNonHTTPSOrHostlessArtworkURLs(url: String) throws {
    let json = """
      {"status":"playing","title":"Track","artworkURL":"\(url)"}
      """
    let reading = try #require(YouTubeMusicParser.parse(json))
    #expect(reading.artwork == nil)
  }

  @Test func rejectsMalformedEmptyAndOversizedPayloads() {
    #expect(YouTubeMusicParser.parse("") == nil)
    #expect(YouTubeMusicParser.parse("   ") == nil)
    #expect(YouTubeMusicParser.parse("{bad json") == nil)
    #expect(YouTubeMusicParser.parse(#"{"status":"buffering"}"#) == nil)
    let oversized =
      #"{"status":"playing","title":""#
      + String(repeating: "a", count: YouTubeMusicParser.maximumPayloadBytes) + #""}"#
    #expect(YouTubeMusicParser.parse(oversized) == nil)
  }

  @Test func sanitizesNegativeElapsedDurationAndPlaybackRate() throws {
    let json = """
      {"status":"playing","title":"Track","duration":-10,"elapsed":-5,"playbackRate":0}
      """
    let reading = try #require(YouTubeMusicParser.parse(json))
    #expect(reading.track?.duration == nil)
    #expect(reading.elapsed == nil)
    #expect(reading.playbackRate == 1)
  }

  // MARK: Snapshot mapping

  @Test func preservesMetadataAndIgnoresSmallPositionDrift() throws {
    let artworkURL = try #require(URL(string: "https://lh3.googleusercontent.com/cover.png"))
    let initial = PlaybackSnapshot(
      source: source,
      track: MediaTrack(id: "ytm:abc", title: "Song", artist: "Artist", duration: 200),
      artwork: .url(artworkURL),
      isPlaying: true,
      elapsed: 10,
      at: baseDate
    )
    let reading = YouTubeMusicReading(
      status: .playing,
      track: MediaTrack(id: "ytm:abc", title: "Song", artist: "Artist", duration: nil),
      elapsed: 20.3,
      artwork: nil
    )
    let merged = try #require(
      YouTubeMusicParser.snapshot(
        from: reading,
        previous: initial,
        source: source,
        at: baseDate.addingTimeInterval(10)
      ))
    #expect(merged.track.duration == 200)
    #expect(merged.artwork == .url(artworkURL))
    #expect(merged.referenceDate == baseDate)
    #expect(merged.elapsed(at: baseDate.addingTimeInterval(10)) == 20)
  }

  @Test func updatesPositionWhenDriftExceedsTolerance() throws {
    let initial = PlaybackSnapshot(
      source: source,
      track: MediaTrack(id: "ytm:abc", title: "Song", duration: 200),
      isPlaying: true,
      elapsed: 10,
      at: baseDate
    )
    let reading = YouTubeMusicReading(
      status: .playing,
      track: MediaTrack(id: "ytm:abc", title: "Song", duration: 200),
      elapsed: 45
    )
    let merged = try #require(
      YouTubeMusicParser.snapshot(
        from: reading,
        previous: initial,
        source: source,
        at: baseDate.addingTimeInterval(5)
      ))
    #expect(merged.elapsed(at: baseDate.addingTimeInterval(5)) == 45)
    #expect(merged.referenceDate == baseDate.addingTimeInterval(5))
  }

  @Test func updatesSnapshotOnPlaybackRateChange() throws {
    let initial = PlaybackSnapshot(
      source: source,
      track: MediaTrack(id: "ytm:abc", title: "Song", duration: 200),
      isPlaying: true,
      playbackRate: 1,
      elapsed: 10,
      at: baseDate
    )
    let reading = YouTubeMusicReading(
      status: .playing,
      track: MediaTrack(id: "ytm:abc", title: "Song", duration: 200),
      elapsed: 20,
      playbackRate: 2
    )
    let merged = try #require(
      YouTubeMusicParser.snapshot(
        from: reading,
        previous: initial,
        source: source,
        at: baseDate.addingTimeInterval(10)
      ))
    #expect(merged.playbackRate == 2)
    #expect(merged.elapsed(at: baseDate.addingTimeInterval(12)) == 24)
  }

  // MARK: Script generation security

  @Test func scriptsEnforceExactOriginBoundaryAndRunningGuard() {
    for browser in YouTubeMusicBrowser.allCases {
      let state = YouTubeMusicScript.stateScript(in: browser)
      #expect(state.source.contains("is not running then"))
      #expect(state.source.contains("with timeout of 5 seconds"))
      #expect(state.source.contains(#"tabURL is "https://music.youtube.com""#))
      #expect(state.source.contains(#"tabURL starts with "https://music.youtube.com/""#))
      #expect(state.source.contains(#"tabURL starts with "https://music.youtube.com?""#))
      #expect(state.source.contains(#"tabURL starts with "https://music.youtube.com#""#))
      #expect(state.arguments.count == 1)
      if browser.isChromium {
        #expect(state.source.contains("execute targetTab javascript"))
      } else {
        #expect(state.source.contains("do JavaScript jsCode in targetTab"))
      }
    }
  }

  @Test(
    arguments: [
      (12.3456, "12345"),
      (-5, "0"),
      (.nan, "0"),
      (.infinity, "0"),
      (1e12, "500000000"),
    ] as [(Double, String)]
  )
  func seekScriptPassesClampedIntegerMillisecondsInArguments(elapsed: Double, expected: String) {
    let safariSeek = YouTubeMusicScript.script(for: .seek(to: elapsed), in: .safari)
    let safariZero = YouTubeMusicScript.script(for: .seek(to: 0), in: .safari)
    #expect(safariSeek.source == safariZero.source)
    #expect(safariSeek.arguments.count == 2)
    #expect(safariSeek.arguments[1] == expected)
    #expect(!safariSeek.source.contains(expected) || expected == "0")
    #expect(safariSeek.source.contains("as integer"))
  }

  @Test(
    arguments: [
      ("execution error: Not authorized to send Apple events to Safari. (-1743)\n", .accessDenied),
      ("execution error: The browser is not running. (-600)", .playerNotRunning),
      ("execution error: Oops (-1728)", .commandFailed("execution error: Oops (-1728)")),
    ] as [(String, MediaError)]
  )
  func mapsScriptErrors(stderr: String, expected: MediaError) {
    #expect(YouTubeMusicScript.error(from: stderr) == expected)
  }

  #if os(macOS)
    @Test func scriptsCompileWithOsacompileWithoutLaunchingBrowsers() async throws {
      let folder = try TemporaryFolder()
      let commands: [PlaybackCommand] = [.play, .pause, .next, .previous, .seek(to: 42)]
      // `osacompile` resolves `application id`, so it needs the browser to be installed.
      let installed = [YouTubeMusicBrowser.safari, .chrome].filter {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleIdentifier) != nil
      }
      for browser in installed {
        let scripts =
          [YouTubeMusicScript.stateScript(in: browser)]
          + commands.map { YouTubeMusicScript.script(for: $0, in: browser) }
        for (index, script) in scripts.enumerated() {
          let sourceFile = try folder.file(
            "\(browser.rawValue)-\(index).applescript", script.source)
          let compiledPath = folder.path("\(browser.rawValue)-\(index).scpt")
          let result = try await BoundedSubprocess.run(
            executable: URL(fileURLWithPath: "/usr/bin/osacompile"),
            arguments: ["-o", compiledPath, sourceFile.path(percentEncoded: false)]
          )
          #expect(result.status == 0, "\(browser.rawValue) script \(index): \(result.errorOutput)")
        }
      }
    }
  #endif
}
