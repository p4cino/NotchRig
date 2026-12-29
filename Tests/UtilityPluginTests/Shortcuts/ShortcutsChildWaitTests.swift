#if os(macOS)
  import Darwin
  import Foundation
  import NotchTestSupport
  import Synchronization
  import Testing

  @testable import PluginShortcuts

  /// Scripted `waitid` results plus two real-process checks that reuse the shell-script pattern
  /// of `ShortcutsProcessRunnerTests`.
  @Suite("ShortcutsChildWait")
  struct ShortcutsChildWaitTests {
    private final class ScriptedPeeks: Sendable {
      private let remaining: Mutex<[(result: Int32, errnoValue: Int32)]>
      private let calls = Mutex(0)

      init(_ script: [(result: Int32, errnoValue: Int32)]) {
        remaining = Mutex(script)
      }

      var callCount: Int { calls.withLock { $0 } }

      func next() -> (result: Int32, errnoValue: Int32) {
        calls.withLock { $0 += 1 }
        return remaining.withLock { $0.isEmpty ? (-1, EINVAL) : $0.removeFirst() }
      }
    }

    @Test func retriesOnEINTRAndThenSeesTheExit() {
      let peeks = ScriptedPeeks([(-1, EINTR), (-1, EINTR), (0, 0)])
      let result = ShortcutsChildWait.waitForExitWithoutReaping(pid: 4242) { _ in peeks.next() }
      #expect(result == .exited)
      #expect(peeks.callCount == 3)
    }

    @Test func echildIsReportedAsUnavailableAndNotRetried() {
      let peeks = ScriptedPeeks([(-1, ECHILD), (0, 0)])
      let result = ShortcutsChildWait.waitForExitWithoutReaping(pid: 4242) { _ in peeks.next() }
      #expect(result == .childUnavailable)
      #expect(peeks.callCount == 1)
    }

    @Test func otherErrorsEndTheWaitExplicitly() {
      let einval = ScriptedPeeks([(-1, EINVAL), (0, 0)])
      #expect(
        ShortcutsChildWait.waitForExitWithoutReaping(pid: 4242) { _ in einval.next() }
          == .failed(errnoValue: EINVAL))
      #expect(einval.callCount == 1)

      // An EINTR before the real failure is still retried, and the failure is not swallowed.
      let mixed = ScriptedPeeks([(-1, EINTR), (-1, EPERM)])
      #expect(
        ShortcutsChildWait.waitForExitWithoutReaping(pid: 4242) { _ in mixed.next() }
          == .failed(errnoValue: EPERM))
      #expect(mixed.callCount == 2)
    }

    @Test func echildFromTheWaitIsReportedAsAWaitFailure() async throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appending(path: "notchhub-shortcuts-echild-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }
      let script = tempDir.appending(path: "quick.sh")
      try Data("#!/bin/sh\necho hi\n".utf8).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

      // The fake wait reaps the child for real and then answers ECHILD, as the kernel would for a
      // child that was reaped elsewhere (SIGCHLD ignored).
      let runner = ProcessShortcutsRunner(executablePath: script.path) { pid in
        var status: Int32 = 0
        _ = waitpid(pid, &status, 0)
        return (-1, ECHILD)
      }
      let result = try await runner.runShortcut(named: ValidatedShortcutName.validate("Gone"))

      guard case .failed(let exitCode, let stderr) = result else {
        Issue.record("Expected failed, got \(result)")
        return
      }
      #expect(exitCode == -1)
      #expect(stderr.contains("errno \(ECHILD)"))
    }

    @Test func aFailedWaitKillsTheGroupAndReportsTheErrnoInsteadOfHanging() async throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appending(path: "notchhub-shortcuts-waitfail-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      // The script publishes its grandchild's PID, and the fake `waitid` below waits for that event.
      // No file is polled and no time budget decides whether the shell was fast enough.
      let pidFile = try ChildProcessEvents.PIDFile(in: tempDir)
      let script = tempDir.appending(path: "spawn-child.sh")
      let body = """
        #!/bin/sh
        trap '' TERM
        /bin/sleep 60 &
        \(pidFile.shellCommand(reporting: "$!"))
        wait
        """
      try Data(body.utf8).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

      // The fake `waitid` fails with EINVAL, but only once the grandchild exists, so the test
      // proves that the group (not just the leader) is killed. It also registers the exit watch
      // while the grandchild is still alive.
      let watch = Mutex<ChildProcessEvents.ExitWatch?>(nil)
      let runner = ProcessShortcutsRunner(executablePath: script.path) { _ in
        if let grandchild = pidFile.blockingPID() {
          watch.withLock { $0 = ChildProcessEvents.ExitWatch(pid: grandchild) }
        }
        return (-1, EINVAL)
      }

      let started = ContinuousClock.now
      let result = try await runner.runShortcut(named: ValidatedShortcutName.validate("WaitFail"))
      let elapsed = started.duration(to: .now)

      guard case .failed(let exitCode, let stderr) = result else {
        Issue.record("Expected failed, got \(result)")
        return
      }
      #expect(exitCode == -1)
      #expect(stderr.contains("errno \(EINVAL)"))
      #expect(elapsed < .seconds(30))

      let exited = try #require(watch.withLock { $0 }, "the grandchild was never reported")
      // Nothing but the group kill ends a `sleep 60`; the guard in `waitForExit` bounds a broken run.
      #expect(await exited.waitForExit())
    }

    @Test func aWaitFailureMessageIsNeverReplacedByWhatTheDyingShellPrints() async throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appending(path: "notchhub-shortcuts-waitmsg-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }
      let readyFile = try ChildProcessEvents.PIDFile(in: tempDir, named: "ready")
      let script = tempDir.appending(path: "noisy.sh")
      // The shell writes to stderr (like a "Killed" job notice) before it is killed. It reports only
      // once its `sleep` runs: a kill that lands while the shell is still forking would leave that
      // `sleep` behind, holding stderr open.
      let body = """
        #!/bin/sh
        trap '' TERM
        echo oops >&2
        /bin/sleep 60 &
        \(readyFile.shellCommand(reporting: "$!"))
        wait
        """
      try Data(body.utf8).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

      // The fake `waitid` fails once the shell reported that it printed its notice and has a child.
      let runner = ProcessShortcutsRunner(executablePath: script.path) { _ in
        _ = readyFile.blockingPID()
        return (-1, EINVAL)
      }
      let result = try await runner.runShortcut(named: ValidatedShortcutName.validate("Noisy"))

      guard case .failed(let exitCode, let stderr) = result else {
        Issue.record("Expected failed, got \(result)")
        return
      }
      #expect(exitCode == -1)
      #expect(stderr.hasPrefix("Could not wait for the shortcuts process (errno \(EINVAL))."))
      #expect(stderr.contains("oops"))
    }

    @Test func inheritableParentDescriptorDoesNotReachTheChild() async throws {
      // `pipe2` is missing on Darwin, so `pipe()` + `FD_CLOEXEC` is not atomic.
      // `POSIX_SPAWN_CLOEXEC_DEFAULT` must therefore keep even a plain inheritable descriptor
      // of this process out of the child.
      var ends: [Int32] = [-1, -1]
      let pipeResult = pipe(&ends)
      try #require(pipeResult == 0)
      let sentinel = fcntl(ends[0], F_DUPFD, 200)
      close(ends[0])
      close(ends[1])
      try #require(sentinel >= 200)
      defer { close(sentinel) }
      let descriptorFlags = fcntl(sentinel, F_GETFD)
      try #require((descriptorFlags & FD_CLOEXEC) == 0)
      try #require(FileManager.default.fileExists(atPath: "/dev/fd/\(sentinel)"))

      let tempDir = FileManager.default.temporaryDirectory
        .appending(path: "notchhub-shortcuts-fdleak-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }
      let script = tempDir.appending(path: "probe.sh")
      let body = """
        #!/bin/sh
        if [ -e /dev/fd/\(sentinel) ]; then echo leaked; else echo clean; fi
        """
      try Data(body.utf8).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

      let runner = ProcessShortcutsRunner(executablePath: script.path)
      let result = try await runner.runShortcut(named: ValidatedShortcutName.validate("Probe"))
      #expect(result == .succeeded(output: "clean"))
    }
  }
#endif
