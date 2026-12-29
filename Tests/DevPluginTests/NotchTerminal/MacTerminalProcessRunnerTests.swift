#if os(macOS)
  import Darwin
  import Foundation
  import Testing

  @testable import PluginNotchTerminal

  @Suite("NotchTerminalMacProcessRunner")
  struct NotchTerminalMacProcessRunnerTests {
    private var defaultEnv: [String: String] {
      TerminalEnvironment.sanitizedEnvironment(from: ["HOME": "/tmp", "PATH": "/usr/bin:/bin"])
    }

    @Test("Captures combined stdout and stderr and exit status")
    func capturesOutputAndExitCode() async throws {
      let runner = MacTerminalProcessRunner()
      let spec = TerminalProcessSpec(
        executable: "/bin/sh",
        arguments: ["-c", "echo out; echo err >&2; exit 7"],
        workingDirectory: "/tmp",
        environment: defaultEnv,
        usedShellMode: true
      )
      let handle = try runner.launch(spec)
      let result = await handle.waitForCompletion()
      #expect(result.exitCode == 7)
      #expect(result.output.contains("out"))
      #expect(result.output.contains("err"))
      #expect(!result.wasCancelled)
    }

    @Test("Caps output at 256 KiB tail without deadlocking")
    func capsOutputAt256KiB() async throws {
      let runner = MacTerminalProcessRunner()
      let spec = TerminalProcessSpec(
        executable: "/bin/sh",
        arguments: ["-c", "yes 0123456789ABCDEF | head -n 20000"],
        workingDirectory: "/tmp",
        environment: defaultEnv,
        usedShellMode: true
      )
      let handle = try runner.launch(spec)
      let result = await handle.waitForCompletion()
      #expect(result.wasTruncated)
      #expect(result.output.utf8.count <= TerminalOutputBuffer.defaultCapacity)
      #expect(result.exitCode == 0)
    }

    @Test("SIGTERM-ignoring child is escalated to SIGKILL on cancel()")
    func cancelEscalatesToSigkill() async throws {
      let runner = MacTerminalProcessRunner(gracePeriod: .milliseconds(150))
      let spec = TerminalProcessSpec(
        executable: "/bin/sh",
        arguments: ["-c", "trap '' TERM; echo ready; sleep 30"],
        workingDirectory: "/tmp",
        environment: defaultEnv,
        usedShellMode: true
      )
      let handle = try runner.launch(spec)
      for await snapshot in handle.outputSnapshots {
        if snapshot.output.contains("ready") {
          break
        }
      }
      handle.cancel()
      let result = await handle.waitForCompletion()
      #expect(result.wasCancelled)
      #expect(result.exitCode == 128 + SIGKILL)
    }

    @Test("killImmediately() kills process group including grandchild holding stdout open")
    func killImmediatelyKillsGrandchild() async throws {
      let runner = MacTerminalProcessRunner()
      let spec = TerminalProcessSpec(
        executable: "/bin/sh",
        arguments: ["-c", "sleep 30 & echo started; wait"],
        workingDirectory: "/tmp",
        environment: defaultEnv,
        usedShellMode: true
      )
      let handle = try runner.launch(spec)
      for await snapshot in handle.outputSnapshots {
        if snapshot.output.contains("started") {
          break
        }
      }
      handle.killImmediately()
      let result = await handle.waitForCompletion()
      #expect(result.wasCancelled)
      #expect(result.exitCode == 128 + SIGKILL)
    }

    @Test("Restores SIGPIPE default disposition so pipeline exits cleanly")
    func sigpipeDefaultDisposition() async throws {
      let runner = MacTerminalProcessRunner()
      let spec = TerminalProcessSpec(
        executable: "/bin/sh",
        arguments: ["-c", "yes hello | head -n 3"],
        workingDirectory: "/tmp",
        environment: defaultEnv,
        usedShellMode: true
      )
      let handle = try runner.launch(spec)
      let result = await handle.waitForCompletion()
      #expect(result.exitCode == 0)
      #expect(result.output.contains("hello"))
    }

    @Test("Uncancelled leader exiting while background child holds stdout finishes promptly")
    func leaderExitWithBackgroundPipeHolderFinishesPromptly() async throws {
      let runner = MacTerminalProcessRunner()
      let spec = TerminalProcessSpec(
        executable: "/bin/sh",
        arguments: ["-c", "echo done; sleep 5 &"],
        workingDirectory: "/tmp",
        environment: defaultEnv,
        usedShellMode: true
      )
      let started = ContinuousClock.now
      let handle = try runner.launch(spec)
      let result = await handle.waitForCompletion()
      let elapsed = started.duration(to: .now)
      #expect(result.exitCode == 0)
      #expect(result.output.contains("done"))
      #expect(elapsed < .seconds(2))
    }

    @Test("A descriptor the parent leaves inheritable does not leak into the child")
    func inheritableParentDescriptorDoesNotReachTheChild() async throws {
      // `pipe2(O_CLOEXEC)` does not exist on Darwin, so the runner creates its pipes and then sets
      // FD_CLOEXEC. `POSIX_SPAWN_CLOEXEC_DEFAULT` is what closes that window: it makes the child
      // start with only the descriptors the file actions hand it. The worst case is a descriptor
      // with no FD_CLOEXEC at all, like one created by unrelated code in this process.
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
      // Control: the descriptor is visible through /dev/fd from this very process.
      try #require(FileManager.default.fileExists(atPath: "/dev/fd/\(sentinel)"))

      let runner = MacTerminalProcessRunner()
      let spec = TerminalProcessSpec(
        executable: "/bin/sh",
        arguments: [
          "-c", "if [ -e /dev/fd/\(sentinel) ]; then echo leaked; else echo clean; fi",
        ],
        workingDirectory: "/tmp",
        environment: defaultEnv,
        usedShellMode: true
      )
      let handle = try runner.launch(spec)
      let result = await handle.waitForCompletion()
      #expect(result.output.contains("clean"))
      #expect(!result.output.contains("leaked"))
    }
  }
#endif
