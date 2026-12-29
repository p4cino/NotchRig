import Foundation
import NotchTestSupport
import Testing

@testable import PluginMediaCore

#if os(macOS)
  @testable import PluginAppleMusic
#endif

struct SubprocessTests {
  private func shell(_ command: String, _ arguments: String...) async throws -> Subprocess.Result {
    try await Subprocess.run(
      executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command, "sh"] + arguments)
  }

  @Test func returnsStatusAndBothOutputs() async throws {
    let result = try await shell("printf out; printf err >&2; exit 3")
    #expect(result.status == 3)
    #expect(result.output == "out")
    #expect(result.errorOutput == "err")
  }

  @Test func passesArgumentsVerbatim() async throws {
    let hostile = "$(touch /tmp/x) \"quoted\" `id` zażółć"
    #expect(try await shell("printf %s \"$1\"", hostile).output == hostile)
  }

  @Test func outputLargerThanPipeBufferDoesNotBlock() async throws {
    let result = try await shell("head -c 1000000 /dev/zero | tr '\\0' a")
    #expect(result.output.utf8.count == 1_000_000)
  }

  @Test func cancellingTerminatesProcess() async throws {
    let start = ContinuousClock.now
    let task = Task { try await shell("exec sleep 30") }
    try await Task.sleep(for: .milliseconds(200))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(ContinuousClock.now - start < .seconds(10))
  }

  @Test func missingExecutableThrows() async {
    await #expect(throws: (any Error).self) {
      try await Subprocess.run(executable: URL(fileURLWithPath: "/nonexistent"), arguments: [])
    }
  }

  #if os(macOS)
    @Test func osascriptReceivesArgumentsVerbatim() async throws {
      let arguments = ["-e", "\" & (do shell script \"id\") & \"", "zażółć 🎵", "--"]
      let script = PlayerScript(
        source: """
          on run argv
            set AppleScript's text item delimiters to linefeed
            return argv as text
          end run
          """,
        arguments: arguments
      )
      #expect(try await ScriptRunner.run(script) == arguments.joined(separator: "\n"))
    }

    /// Reading its dictionary does not launch Music, and the script stops before contacting it.
    @Test func scriptRefusesToLaunchPlayer() async throws {
      await #expect(throws: MediaError.playerNotRunning) {
        try await ScriptRunner.run(
          PlayerScript(telling: "com.apple.Music", to: "play"))
      }
    }

    /// Compiling against Music's scripting dictionary validates AppleScript terms without running
    /// or launching the app.
    @Test func appleMusicScriptsCompileAgainstMusicDictionary() async throws {
      let folder = try TemporaryFolder()
      let player = AppleMusicPlayer()
      let commands: [PlaybackCommand] = [.play, .pause, .next, .previous, .seek(to: 1)]
      let scripts =
        [player.stateScript, try #require(player.artworkScript(for: MediaTrack(title: "Song")))]
        + commands.map(player.script)
      for (index, script) in scripts.enumerated() {
        let source = try folder.file("script-\(index).applescript", script.source)
        let compiled = folder.path("script-\(index).scpt")
        let result = try await Subprocess.run(
          executable: URL(fileURLWithPath: "/usr/bin/osacompile"),
          arguments: ["-o", compiled, source.path(percentEncoded: false)]
        )
        #expect(result.status == 0, "\(result.errorOutput)")
      }
    }
  #endif
}
