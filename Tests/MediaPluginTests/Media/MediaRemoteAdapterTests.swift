import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import ProcessSpawn
import Testing

@testable import PluginMediaCore
@testable import PluginYouTubeMusic

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

@MainActor
private final class MockAdapterTransport: MediaRemoteAdapterTransport {
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private(set) var isStreaming = false
  private(set) var lastStreamArgs: [String] = []
  private(set) var commandCalls: [[String]] = []
  var commandResult = BoundedSubprocess.Result(status: 0, output: "", errorOutput: "")
  var commandError: (any Error)?
  var startError: (any Error)?
  private var onEvent: (@MainActor (MediaRemoteAdapterStreamEvent) -> Void)?

  func emit(_ event: MediaRemoteAdapterStreamEvent) {
    onEvent?(event)
  }

  func startStream(
    configuration: MediaRemoteAdapterConfiguration,
    onEvent: @escaping @MainActor (MediaRemoteAdapterStreamEvent) -> Void
  ) throws {
    if let startError {
      throw startError
    }
    startCount += 1
    isStreaming = true
    lastStreamArgs = configuration.streamArguments
    self.onEvent = onEvent
  }

  func runCommand(
    configuration: MediaRemoteAdapterConfiguration,
    arguments: [String]
  ) async throws -> BoundedSubprocess.Result {
    commandCalls.append(arguments)
    if let commandError {
      throw commandError
    }
    return commandResult
  }

  func stopAllSynchronously() {
    stopCount += 1
    isStreaming = false
    onEvent = nil
  }
}

struct MediaRemoteAdapterTests {
  private let source = MediaSource.ID("mediaremote-adapter")
  private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

  private func makeValidPair(in folder: TemporaryFolder) throws -> (
    script: String, framework: String
  ) {
    let scriptURL = try folder.file("mediaremote-adapter.pl", "#!/usr/bin/perl\nprint \"{}\";\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: scriptURL.path)
    let frameworkURL = URL(fileURLWithPath: folder.path("MediaRemoteAdapter.framework"))
    try FileManager.default.createDirectory(at: frameworkURL, withIntermediateDirectories: true)
    try Data("binary".utf8).write(to: frameworkURL.appending(path: "MediaRemoteAdapter"))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: frameworkURL.path)
    return (scriptURL.path, frameworkURL.path)
  }

  // MARK: Configuration validation

  @Test func validatesValidPairAndBuildsExactArgumentArrays() throws {
    let folder = try TemporaryFolder()
    let pair = try makeValidPair(in: folder)
    let result = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script,
      frameworkPath: pair.framework
    )
    let config = try result.get()
    #expect(config.streamArguments == [pair.script, pair.framework, "stream", "--no-diff"])
    #expect(config.getArguments == [pair.script, pair.framework, "get"])
    #expect(config.commandArguments(for: .play) == [pair.script, pair.framework, "send", "0"])
    #expect(config.commandArguments(for: .pause) == [pair.script, pair.framework, "send", "1"])
    #expect(config.commandArguments(for: .next) == [pair.script, pair.framework, "send", "4"])
    #expect(config.commandArguments(for: .previous) == [pair.script, pair.framework, "send", "5"])
    #expect(
      config.commandArguments(for: .seek(to: 12.5))
        == [pair.script, pair.framework, "seek", "12500000"])
    #expect(
      config.commandArguments(for: .seek(to: -5)) == [pair.script, pair.framework, "seek", "0"])
    #expect(
      config.commandArguments(for: .seek(to: .nan)) == [pair.script, pair.framework, "seek", "0"])
    #expect(
      config.commandArguments(for: .seek(to: 1e12))
        == [pair.script, pair.framework, "seek", "500000000000"])
  }

  @Test func rejectsInvalidConfigurationPaths() throws {
    let folder = try TemporaryFolder()
    let pair = try makeValidPair(in: folder)

    #expect(
      MediaRemoteAdapterConfiguration.validate(scriptPath: "", frameworkPath: "")
        == .failure(.notConfigured)
    )

    // Relative and traversal paths.
    if case .failure(.invalidScript) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: "relative/mediaremote-adapter.pl", frameworkPath: pair.framework)
    {
    } else {
      Issue.record("Expected relative script path rejection")
    }
    if case .failure(.invalidScript) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: "/tmp/../etc/passwd", frameworkPath: pair.framework)
    {
    } else {
      Issue.record("Expected '..' script path rejection")
    }
    if case .failure(.invalidScript) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script + "\0evil", frameworkPath: pair.framework)
    {
    } else {
      Issue.record("Expected NUL byte script path rejection")
    }

    // Wrong framework extension.
    let badFramework = URL(fileURLWithPath: folder.path("NotAFramework.bundle"))
    try FileManager.default.createDirectory(at: badFramework, withIntermediateDirectories: true)
    if case .failure(.invalidFramework) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script, frameworkPath: badFramework.path)
    {
    } else {
      Issue.record("Expected non-.framework rejection")
    }

    // World-writable script and framework must be rejected.
    try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: pair.script)
    if case .failure(.invalidScript) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script, frameworkPath: pair.framework)
    {
    } else {
      Issue.record("Expected world-writable script rejection")
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: pair.script)
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: pair.framework)
    if case .failure(.invalidFramework) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script, frameworkPath: pair.framework)
    {
    } else {
      Issue.record("Expected world-writable framework rejection")
    }
  }

  // MARK: Stream & payload decoding

  @Test func decodesFullDiffNullClearingAndBarePayloads() throws {
    var decoder = MediaRemoteAdapterStreamDecoder()
    let cover = Data([0x89, 0x50, 0x4E, 0x47])
    let encodedCover = cover.base64EncodedString()

    let full = """
      {"type":"data","diff":false,"payload":{"title":"Track 1","artist":"Artist 1","album":"Album 1","duration":240,"elapsedTime":30,"playbackRate":1.5,"playing":true,"timestamp":"2026-12-26T18:00:00.500Z","uniqueIdentifier":42,"parentApplicationBundleIdentifier":"com.google.Chrome","artworkData":"\(encodedCover)"}}
      """
    guard case .payload(let p1) = decoder.decodeLine(full) else {
      Issue.record("Expected decoded payload")
      return
    }
    #expect(p1.title == "Track 1")
    #expect(p1.artist == "Artist 1")
    #expect(p1.duration == 240)
    #expect(p1.elapsedTime == 30)
    #expect(p1.playbackRate == 1.5)
    #expect(p1.isPlaying == true)
    #expect(p1.trackIdentifier == "42")
    #expect(p1.bundleIdentifier == "com.google.Chrome")
    #expect(p1.artworkData == cover)
    #expect(p1.timestamp != nil)

    let snap = try #require(
      MediaRemoteAdapterStreamDecoder.snapshot(from: p1, source: source, fallbackNow: baseDate))
    #expect(snap.track.id == "mra:42")
    #expect(snap.artwork == .data(cover))
    #expect(snap.playbackRate == 1.5)

    // Diff updates title and clears album & artwork with explicit null.
    let diff = """
      {"type":"data","diff":true,"payload":{"title":"Track 2","album":null,"artworkData":null,"playing":false,"elapsedTimeMicros":12500000,"durationMicros":180000000,"timestamp":"2026-12-26T18:01:00Z"}}
      """
    guard case .payload(let p2) = decoder.decodeLine(diff) else {
      Issue.record("Expected merged diff payload")
      return
    }
    #expect(p2.title == "Track 2")
    #expect(p2.artist == "Artist 1")
    #expect(p2.album == nil)
    #expect(p2.artworkData == nil)
    #expect(p2.isPlaying == false)
    #expect(p2.elapsedTime == 12.5)
    #expect(p2.duration == 180)

    // Empty object clears state.
    #expect(decoder.decodeLine(#"{"type":"data","diff":false,"payload":{}}"#) == .empty)

    // Bare `get` object works and supports `elapsedTimeNow` fallback.
    let bare = #"{"title":"Bare Track","playing":1,"elapsedTimeNow":9.5}"#
    guard case .payload(let p3) = decoder.decodeLine(bare) else {
      Issue.record("Expected bare payload")
      return
    }
    #expect(p3.title == "Bare Track")
    #expect(p3.isPlaying == nil, "numeric 1 must not be treated as boolean true")
    #expect(p3.elapsedTime == 9.5)
  }

  @Test func rejectsMalformedLinesAndOversizedArtwork() {
    var decoder = MediaRemoteAdapterStreamDecoder()
    #expect(decoder.decodeLine("not json at all") == .malformed)
    #expect(decoder.decodeLine(#"["array"]"#) == .malformed)
    #expect(decoder.decodeLine(#"{"type":"other","payload":{}}"#) == .malformed)
    #expect(decoder.decodeLine("") == .empty)

    let hugeEncoded = String(
      repeating: "A", count: MediaRemoteAdapterStreamDecoder.maximumEncodedArtworkCharacters + 4)
    let json =
      #"{"type":"data","diff":false,"payload":{"title":"Big","artworkData":""# + hugeEncoded
      + #""}}"#
    guard case .payload(let payload) = decoder.decodeLine(json) else {
      Issue.record("Expected payload with oversized artwork stripped")
      return
    }
    #expect(payload.artworkData == nil)
  }

  @Test func boundedLineSplitterDropsOversizedLineAndRecovers() {
    var splitter = BoundedLineSplitter(limit: 8)
    let lines = splitter.append(Data("1234567890\nabcd\r\nef".utf8))
    #expect(lines == ["abcd"])
    #expect(splitter.finish() == "ef")
  }

  // MARK: Provider behavior

  @MainActor
  @Test func providerDegradesCleanlyWhenUnconfiguredAndDoesNotRespawnOnCrash() async throws {
    let folder = try TemporaryFolder()
    let pair = try makeValidPair(in: folder)
    let store = InMemoryStore()
    let hub = NotchRig(store: store)
    let context = PluginContext(
      manifest: YouTubeMusicPlugin.manifest, host: hub.activitiesHostStub, store: store)
    let transport = MockAdapterTransport()
    var statuses: [MediaRemoteAdapterStatus] = []

    let provider = MediaRemoteAdapterProvider(
      context: context,
      transport: transport,
      scriptPath: "",
      frameworkPath: "",
      ignoredBundleIdentifiers: { ["com.spotify.client"] },
      onStatusChange: { statuses.append($0) }
    )
    var states: [MediaProviderState] = []
    provider.start { states.append($0) }
    #expect(provider.status == .notConfigured)
    #expect(transport.startCount == 0)
    #expect(states.last == .notRunning)

    // Reconfigure with valid paths starts the stream.
    provider.reconfigure(scriptPath: pair.script, frameworkPath: pair.framework)
    #expect(transport.startCount == 1)
    #expect(provider.status == .waitingForMedia)

    // Corrupt line is ignored cleanly.
    transport.emit(.line("{corrupt"))
    #expect(provider.status == .waitingForMedia)

    // Ignored bundle yields idle.
    transport.emit(
      .line(
        #"{"type":"data","diff":false,"payload":{"title":"Song","playing":true,"bundleIdentifier":"com.spotify.client"}}"#
      )
    )
    #expect(states.last == .idle)

    // Valid generic source becomes loaded and accepts commands.
    transport.emit(
      .line(
        #"{"type":"data","diff":false,"payload":{"title":"Podcast","playing":true,"duration":100,"elapsedTime":10,"bundleIdentifier":"com.apple.podcasts"}}"#
      )
    )
    #expect(states.last?.snapshot?.track.title == "Podcast")
    try await provider.send(.pause)
    #expect(transport.commandCalls.last?.suffix(2) == ["send", "1"])

    // Failed command reverts optimistic state.
    transport.commandResult = BoundedSubprocess.Result(status: 2, output: "", errorOutput: "boom")
    await #expect(throws: MediaError.commandFailed("boom")) {
      try await provider.send(.play)
    }
    #expect(states.last?.snapshot?.isPlaying == false)

    // Unexpected exit does not auto-respawn in a loop.
    let startsBeforeCrash = transport.startCount
    transport.emit(.exited(status: 1, stderr: "crashed"))
    #expect(transport.startCount == startsBeforeCrash)
    #expect(provider.status == .failed("crashed"))
    #expect(states.last == .notRunning)

    // Manual refresh retries once.
    provider.refresh()
    #expect(transport.startCount == startsBeforeCrash + 1)

    provider.stop()
    #expect(!transport.isStreaming)
    #expect(provider.status == .disabled)
    #expect(!statuses.isEmpty)
  }

  @Test func storesResolvedPathsAndRejectsUntrustedLocations() throws {
    let folder = try TemporaryFolder()
    let pair = try makeValidPair(in: folder)
    let fileManager = FileManager.default

    // A symlink is resolved once and the canonical path is what gets executed.
    let linkedScript = folder.path("linked-adapter.pl")
    try fileManager.createSymbolicLink(atPath: linkedScript, withDestinationPath: pair.script)
    let resolved = try MediaRemoteAdapterConfiguration.validate(
      scriptPath: linkedScript, frameworkPath: pair.framework
    ).get()
    #expect(resolved.scriptPath == pair.script)
    #expect(resolved.frameworkPath == pair.framework)

    // The `.framework` suffix must be on the resolved directory, not on a link to anything.
    let plain = URL(fileURLWithPath: folder.path("Plain"))
    try fileManager.createDirectory(at: plain, withIntermediateDirectories: true)
    try Data("binary".utf8).write(to: plain.appending(path: "Plain"))
    let disguised = folder.path("Disguised.framework")
    try fileManager.createSymbolicLink(atPath: disguised, withDestinationPath: plain.path)
    if case .failure(.invalidFramework) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script, frameworkPath: disguised)
    {
    } else {
      Issue.record("Expected a linked non-framework directory to be rejected")
    }

    // The binary Perl loads must exist.
    let hollow = URL(fileURLWithPath: folder.path("Hollow.framework"))
    try fileManager.createDirectory(at: hollow, withIntermediateDirectories: true)
    if case .failure(.invalidFramework) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script, frameworkPath: hollow.path)
    {
    } else {
      Issue.record("Expected a framework without its binary to be rejected")
    }

    // Group-writable script, framework binary and parent directory are all rejected.
    try fileManager.setAttributes([.posixPermissions: 0o664], ofItemAtPath: pair.script)
    if case .failure(.invalidScript) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script, frameworkPath: pair.framework)
    {
    } else {
      Issue.record("Expected group-writable script rejection")
    }
    try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: pair.script)

    let binary = pair.framework + "/MediaRemoteAdapter"
    try fileManager.setAttributes([.posixPermissions: 0o666], ofItemAtPath: binary)
    if case .failure(.invalidFramework) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: pair.script, frameworkPath: pair.framework)
    {
    } else {
      Issue.record("Expected writable framework binary rejection")
    }
    try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: binary)

    let loose = URL(fileURLWithPath: folder.path("loose"))
    try fileManager.createDirectory(at: loose, withIntermediateDirectories: true)
    try fileManager.setAttributes([.posixPermissions: 0o775], ofItemAtPath: loose.path)
    let looseScript = loose.appending(path: "adapter.pl")
    try Data("#!/usr/bin/perl\n".utf8).write(to: looseScript)
    try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: looseScript.path)
    if case .failure(.invalidScript) = MediaRemoteAdapterConfiguration.validate(
      scriptPath: looseScript.path, frameworkPath: pair.framework)
    {
    } else {
      Issue.record("Expected group-writable parent directory rejection")
    }
  }

  @Test func lineSplitterNeverEmitsEmptyLines() {
    var splitter = BoundedLineSplitter(limit: 64)
    let lines = splitter.append(Data("\n\n{\"a\":1}\n\r\n\n{\"b\":2}\r\n".utf8))
    #expect(lines == ["{\"a\":1}", "{\"b\":2}"])
    #expect(splitter.append(Data("\n\n\n".utf8)).isEmpty)
    #expect(splitter.finish() == nil)
  }

  // MARK: Real subprocess tests (no shell)

  @MainActor
  @Test func boundedSubprocessKillsAHungChildAtTheTimeout() async throws {
    await #expect(throws: SubprocessError.timedOut) {
      _ = try await BoundedSubprocess.run(
        executable: URL(fileURLWithPath: "/bin/sleep"),
        arguments: ["60"],
        timeout: 0.3
      )
    }
    let quick = try await BoundedSubprocess.run(
      executable: URL(fileURLWithPath: "/bin/echo"),
      arguments: ["ok"],
      timeout: 30
    )
    #expect(quick.status == 0)
    #expect(quick.output == "ok\n")
  }

  @MainActor
  @Test func realPerlStreamIgnoresSIGTERMButDiesSynchronouslyOnSIGKILL() async throws {
    let folder = try TemporaryFolder()
    let pidFile = folder.path("child.pid")
    let scriptURL = try folder.file(
      "stub-adapter.pl",
      """
      use strict;
      use warnings;
      $SIG{TERM} = 'IGNORE';
      $| = 1;
      open(my $fh, '>', '\(pidFile)') or die $!;
      print $fh $$;
      close($fh);
      print "not-json\\n";
      print '{"type":"data","diff":false,"payload":{"title":"Perl Track","playing":true}}' . "\\n";
      sleep 60;
      """
    )
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: scriptURL.path)
    let frameworkURL = URL(fileURLWithPath: folder.path("MediaRemoteAdapter.framework"))
    try FileManager.default.createDirectory(at: frameworkURL, withIntermediateDirectories: true)
    try Data("binary".utf8).write(to: frameworkURL.appending(path: "MediaRemoteAdapter"))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: frameworkURL.path)

    let config = try MediaRemoteAdapterConfiguration.validate(
      scriptPath: scriptURL.path,
      frameworkPath: frameworkURL.path
    ).get()

    let transport = ProcessMediaRemoteAdapterTransport()
    var receivedLines: [String] = []
    var receivedExit = false
    try transport.startStream(configuration: config) { event in
      switch event {
      case .line(let line):
        receivedLines.append(line)
      case .exited:
        receivedExit = true
      }
    }

    try await wait { receivedLines.count >= 2 && FileManager.default.fileExists(atPath: pidFile) }
    #expect(receivedLines.contains("not-json"))
    #expect(receivedLines.contains { $0.contains("Perl Track") })

    let pidText = try folder.text("child.pid").trimmingCharacters(in: .whitespacesAndNewlines)
    let pid = try #require(pid_t(pidText))
    // Registered while the child is alive, so its exit cannot be missed. A SIGKILLed child is dead
    // at once; who reaps the zombie is not what this test is about.
    let exited = try #require(ChildProcessEvents.ExitWatch(pid: pid))

    let start = ContinuousClock.now
    transport.stopAllSynchronously()
    #expect(ContinuousClock.now - start < .seconds(2))

    #expect(await exited.waitForExit())
    #expect(!receivedExit)
  }

  @MainActor
  @Test func boundedSubprocessStripsDangerousEnvAndEnforcesOutputLimit() async throws {
    let folder = try TemporaryFolder()
    let envScript = try folder.file(
      "env-check.pl",
      """
      use strict;
      use warnings;
      my $leaked = (exists $ENV{PERL5OPT} || exists $ENV{DYLD_INSERT_LIBRARIES}) ? "LEAK" : "CLEAN";
      print $leaked;
      """
    )
    let cleaned = CleanProcessEnvironment.make(from: [
      "PATH": "/evil/bin",
      "PERL5OPT": "-Mevil",
      "DYLD_INSERT_LIBRARIES": "/evil.dylib",
      "HOME": "/Users/test",
    ])
    #expect(cleaned["PATH"] == "/usr/bin:/bin")
    #expect(cleaned["PERL5OPT"] == nil)
    #expect(cleaned["DYLD_INSERT_LIBRARIES"] == nil)

    let envResult = try await BoundedSubprocess.run(
      executable: URL(fileURLWithPath: "/usr/bin/perl"),
      arguments: [envScript.path],
      environment: cleaned
    )
    #expect(envResult.status == 0)
    #expect(envResult.output == "CLEAN")

    let floodScript = try folder.file(
      "flood.pl",
      """
      use strict;
      use warnings;
      $| = 1;
      print "a" x 4096 for 1..50;
      """
    )
    await #expect(throws: SubprocessError.self) {
      _ = try await BoundedSubprocess.run(
        executable: URL(fileURLWithPath: "/usr/bin/perl"),
        arguments: [floodScript.path],
        maxOutputBytes: 1024
      )
    }
  }
}

@MainActor
private final class DummyPluginHost: PluginHost {
  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
}

extension NotchRig {
  fileprivate var activitiesHostStub: any PluginHost {
    DummyPluginHost()
  }
}
