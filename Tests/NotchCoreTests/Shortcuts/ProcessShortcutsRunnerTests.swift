#if os(macOS)
  import Darwin
  import Foundation
  import Testing

  @testable import PluginShortcuts

  @Suite("ProcessShortcutsRunner macOS spawn and process-group teardown")
  struct ShortcutsProcessRunnerTests {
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

      // The script reports its grandchild through a FIFO the test already holds open, so the test
      // waits for that event and not for a file to show up within a time budget.
      let pidPipe = try ChildProcessEvents.PIDPipe(in: tempDir)

      let script = tempDir.appending(path: "spawn-child.sh")
      let body = """
        #!/bin/sh
        trap '' TERM
        /bin/sleep 60 &
        echo $! > "\(pidPipe.path)"
        wait
        """
      try Data(body.utf8).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

      let runner = ProcessShortcutsRunner(executablePath: script.path)
      let name = try ValidatedShortcutName.validate("KillTest")
      let task = Task {
        try await runner.runShortcut(named: name)
      }
      // A failed `#require` below must not leave the script and its `sleep 60` behind.
      defer { runner.cancelAll() }

      let pid = try #require(await pidPipe.reportedPID())
      #expect(kill(pid, 0) == 0)

      // Registered while the grandchild is alive, so its exit cannot be missed.
      let exited = try #require(ChildProcessEvents.ExitWatch(pid: pid))
      runner.cancelAll()
      let result = try await task.value
      #expect(result == .cancelled)

      // The group kill ends the grandchild. Nothing else would for 60 seconds; the guard in
      // `waitForExit` only bounds a broken run.
      #expect(await exited.waitForExit())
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
