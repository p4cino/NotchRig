#if os(macOS)
  import Foundation
  import Testing

  @testable import PluginBookmarks

  /// The process side of the runner, against the real `/usr/bin/osascript` and scripts that touch
  /// no application, so no permission is involved. Everything else in the plugin uses fakes.
  struct OsascriptRunnerTests {
    private let runner = OsascriptRunner()

    @Test func returnsWhatTheScriptPrints() async throws {
      #expect(try await runner.run(source: #"return "ok""#) == "ok\n")
    }

    @Test func aRealAnswerParsesAsData() async throws {
      let source = """
        return "page" & (ASCII character 31) & "https://example.com/" & (ASCII character 31) \
        & "line one" & linefeed & "say \\"hi\\" & (do shell script \\"x\\")"
        """
      let answer = try await runner.run(source: source)
      #expect(
        try BrowserCaptureScript.parse(answer)
          == .page(
            url: "https://example.com/", title: "line one\nsay \"hi\" & (do shell script \"x\")"))
    }

    @Test func mapsAnErrorNumber() async throws {
      await #expect(throws: BrowserScriptFailure.notAuthorized) {
        try await runner.run(source: #"error "no" number -1743"#)
      }
      await #expect(throws: BrowserScriptFailure.failed(code: -10000)) {
        try await runner.run(source: #"error "odd" number -10000"#)
      }
    }

    @Test func anApplicationThatIsNotInstalledIsRecognized() async throws {
      await #expect(throws: BrowserScriptFailure.notInstalled) {
        try await runner.run(
          source: #"tell application id "invalid.notinstalled.bundle" to return 1"#)
      }
    }

    @Test func tooMuchOutputStopsTheProcess() async throws {
      let source = #"return do shell script "head -c 400000 /dev/zero | tr '\\0' 'a'""#
      await #expect(throws: BrowserScriptFailure.outputTooLarge) {
        try await runner.run(source: source)
      }
    }

    @Test func cancellingKillsTheProcess() async throws {
      let clock = ContinuousClock()
      let started = clock.now
      let task = Task { try await runner.run(source: "delay 30") }
      try await Task.sleep(for: .milliseconds(400))
      task.cancel()

      await #expect(throws: CancellationError.self) { try await task.value }
      #expect(clock.now - started < .seconds(10))
    }

    @Test func cancellingBeforeItStartsRunsNothing() async throws {
      let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await runner.run(source: "delay 30")
      }
      await #expect(throws: CancellationError.self) { try await task.value }
    }
  }
#endif
