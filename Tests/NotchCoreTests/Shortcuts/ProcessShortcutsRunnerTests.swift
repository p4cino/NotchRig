#if os(macOS)
  import Darwin
  import Foundation
  import Testing

  @testable import PluginShortcuts

  @Suite("ProcessShortcutsRunner macOS spawn and process-group teardown")
  struct ProcessShortcutsRunnerTests {
    @Test func drainsLargeOutputBeyondPipeBufferWithoutDeadlock() async throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appending(path: "notchhub-shortcuts-test-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let script = tempDir.appending(path: "big-output.sh")
      let body = """
        #!/bin/sh
        head -c 400000 /dev/zero | tr '\\0' 'A'
        echo "done"
        """
      try Data(body.utf8).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

      let runner = ProcessShortcutsRunner(executablePath: script.path)
      let name = try ValidatedShortcutName.validate("Test")
      let result = try await runner.runShortcut(named: name)
      guard case .succeeded(let output) = result else {
        Issue.record("Expected succeeded, got \(result)")
        return
      }
      #expect(output.utf8.count == ProcessShortcutsRunner.maxOutputBytes)
    }

    @Test func cancelAllKillsGrandchildProcessGroupWithSIGKILL() async throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appending(path: "notchhub-shortcuts-pgroup-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let pidFile = tempDir.appending(path: "grandchild.pid")
      let script = tempDir.appending(path: "spawn-child.sh")
      let body = """
        #!/bin/sh
        trap '' TERM
        /bin/sleep 60 &
        echo $! > "\(pidFile.path)"
        wait
        """
      try Data(body.utf8).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

      let runner = ProcessShortcutsRunner(executablePath: script.path)
      let name = try ValidatedShortcutName.validate("KillTest")
      let task = Task {
        try await runner.runShortcut(named: name)
      }

      // Wait briefly for grandchild PID file to appear (bounded spin).
      var grandchildPID: pid_t?
      for _ in 0..<200 {
        if let text = try? String(contentsOf: pidFile, encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines),
          let parsed = pid_t(text), parsed > 0
        {
          grandchildPID = parsed
          break
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      let pid = try #require(grandchildPID)
      #expect(kill(pid, 0) == 0)

      runner.cancelAll()
      let result = try await task.value
      #expect(result == .cancelled)

      // Verify grandchild is gone (ESRCH) within a short window.
      var alive = true
      for _ in 0..<100 {
        if kill(pid, 0) != 0 && errno == ESRCH {
          alive = false
          break
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(!alive)
    }

    @Test func missingExecutableReportsBinaryUnavailable() async throws {
      let runner = ProcessShortcutsRunner(executablePath: "/nonexistent/notchhub/shortcuts")
      let name = try ValidatedShortcutName.validate("Any")
      let result = try await runner.runShortcut(named: name)
      #expect(result == .binaryUnavailable)

      await #expect(throws: ShortcutsListError.binaryUnavailable) {
        _ = try await runner.listShortcuts()
      }
    }
  }
#endif
