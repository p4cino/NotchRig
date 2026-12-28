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
      let fifoPath = tempDir.appending(path: "grandchild.pid").path
      try #require(mkfifo(fifoPath, 0o600) == 0)
      let fifo = open(fifoPath, O_RDWR)
      try #require(fifo >= 0)
      defer { close(fifo) }

      let script = tempDir.appending(path: "spawn-child.sh")
      let body = """
        #!/bin/sh
        trap '' TERM
        /bin/sleep 60 &
        echo $! > "\(fifoPath)"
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

      let pid = try #require(await ShortcutsProcessEvents.reportedPID(from: fifo))
      #expect(kill(pid, 0) == 0)

      // Registered while the grandchild is alive, so its exit cannot be missed.
      let exited = try #require(ShortcutsProcessEvents.watchForExit(of: pid))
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

  /// Waits for events of a child process without sleeping or polling. Each wait blocks one
  /// dispatch thread in `poll(2)` or `kevent(2)`; the long limit only stops a broken run from
  /// hanging, it is never what a passing test waits for.
  enum ShortcutsProcessEvents {
    static let limitMilliseconds: Int32 = 60_000

    /// The PID the script wrote to the FIFO (opened read-write by the caller).
    static func reportedPID(from fifo: Int32) async -> pid_t? {
      await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
          var descriptor = pollfd(fd: fifo, events: Int16(POLLIN), revents: 0)
          guard poll(&descriptor, 1, limitMilliseconds) > 0 else {
            return continuation.resume(returning: nil)
          }
          var buffer = [UInt8](repeating: 0, count: 32)
          let count = read(fifo, &buffer, buffer.count)
          let text = count > 0 ? String(decoding: buffer.prefix(count), as: UTF8.self) : ""
          let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
          continuation.resume(returning: pid.flatMap { $0 > 0 ? $0 : nil })
        }
      }
    }

    /// A kqueue that reports the exit of `pid`. A zombie counts as exited: the process is dead,
    /// and who reaps it is not the runner's business. `nil` when the watch could not be set up.
    static func watchForExit(of pid: pid_t) -> ExitWatch? {
      let queue = kqueue()
      guard queue >= 0 else { return nil }
      var change = kevent(
        ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
        fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
      // ESRCH: already gone, which also counts. Anything else is not a usable watch.
      let status = kevent(queue, &change, 1, nil, 0, nil)
      let alreadyGone = status == -1 && errno == ESRCH
      guard status == 0 || alreadyGone else {
        close(queue)
        return nil
      }
      return ExitWatch(queue: queue, alreadyGone: alreadyGone)
    }

    final class ExitWatch: Sendable {
      private let queue: Int32
      private let alreadyGone: Bool

      fileprivate init(queue: Int32, alreadyGone: Bool) {
        self.queue = queue
        self.alreadyGone = alreadyGone
      }

      func waitForExit() async -> Bool {
        let queue = queue
        if alreadyGone {
          close(queue)
          return true
        }
        return await withCheckedContinuation { continuation in
          DispatchQueue.global().async {
            var event = kevent()
            let seconds = Int(ShortcutsProcessEvents.limitMilliseconds / 1000)
            var limit = timespec(tv_sec: seconds, tv_nsec: 0)
            let count = kevent(queue, nil, 0, &event, 1, &limit)
            close(queue)
            continuation.resume(returning: count == 1 && event.filter == Int16(EVFILT_PROC))
          }
        }
      }
    }
  }
#endif
