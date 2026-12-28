import Foundation
import Synchronization
import Testing

@testable import PluginFileConverter

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

struct FFmpegRunnerTests {
  @Test func validateExecutableRejectsEmptyRelativeMissingAndDirectory() throws {
    let empty = FFmpegRunner.validateExecutable(at: "")
    #expect(isFailure(empty))
    let whitespace = FFmpegRunner.validateExecutable(at: "   \n")
    #expect(isFailure(whitespace))
    let relative = FFmpegRunner.validateExecutable(at: "ffmpeg")
    #expect(isFailure(relative))
    let nul = FFmpegRunner.validateExecutable(at: "/usr/bin/ff\0mpeg")
    #expect(isFailure(nul))
    let missing = FFmpegRunner.validateExecutable(at: "/nonexistent/path/ffmpeg-test-missing")
    #expect(isFailure(missing))

    let tempDir = FileManager.default.temporaryDirectory
      .appending(component: "fc-ffmpeg-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    #expect(isFailure(FFmpegRunner.validateExecutable(at: tempDir.path)))

    let nonExec = tempDir.appending(component: "not-exec")
    try Data("#!/bin/sh\n".utf8).write(to: nonExec)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path)
    #expect(isFailure(FFmpegRunner.validateExecutable(at: nonExec.path)))

    let exec = tempDir.appending(component: "fake-ffmpeg")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exec)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exec.path)
    let resolved = try FFmpegRunner.validateExecutable(at: exec.path).get()
    #expect(resolved.hasPrefix("/"))

    // Symlink pointing to an executable (Homebrew style) is allowed and resolved.
    let link = tempDir.appending(component: "ffmpeg-link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: exec)
    let linkResolved = try FFmpegRunner.validateExecutable(at: link.path).get()
    #expect(linkResolved == resolved)
  }

  @Test func buildArgumentsHardensProtocolsAndPathsWithoutShell() throws {
    let input = URL(filePath: "/tmp/my clip; rm -rf.mov")
    let output = URL(filePath: "/tmp/out/my clip.mp3")
    let args = try FFmpegRunner.buildArguments(input: input, to: .mp3, output: output)

    #expect(args.contains("-nostdin"))
    #expect(args.contains("-n"))
    let whitelistIdx = try #require(args.firstIndex(of: "-protocol_whitelist"))
    let inputIdx = try #require(args.firstIndex(of: "-i"))
    #expect(whitelistIdx < inputIdx)
    #expect(args[whitelistIdx + 1] == "file")
    #expect(args.contains("-enable_drefs"))
    #expect(args[inputIdx + 1] == "file:\(input.path)")
    #expect(args.last == "file:\(output.path)")
    #expect(args.contains("libmp3lame"))
  }

  @Test func buildArgumentsWhitelistsInputFormatsBeforeTheInput() throws {
    let args = try FFmpegRunner.buildArguments(
      input: URL(filePath: "/tmp/clip.mov"), to: .mp3, output: URL(filePath: "/tmp/out/clip.mp3"))

    let protocolIdx = try #require(args.firstIndex(of: "-protocol_whitelist"))
    let formatIdx = try #require(args.firstIndex(of: "-format_whitelist"))
    let inputIdx = try #require(args.firstIndex(of: "-i"))
    #expect(protocolIdx < inputIdx)
    #expect(formatIdx < inputIdx)
    #expect(args[formatIdx + 1] == FFmpegRunner.inputFormatWhitelist)
    // Only input options precede `-i`: the whitelist must not end up as an output option.
    #expect(formatIdx + 1 < inputIdx)
  }

  @Test func inputFormatWhitelistCoversEveryFFmpegInputAndNoPlaylistDemuxer() {
    let allowed = Set(FFmpegRunner.inputFormatWhitelist.split(separator: ",").map(String.init))

    // The demuxer ffmpeg picks for each extension the converter hands to it.
    let demuxerByExtension: [String: String] = [
      "mp4": "mov", "mov": "mov", "m4v": "mov", "m4a": "mov",
      "wav": "wav", "mp3": "mp3", "aac": "aac", "gif": "gif",
    ]
    let videoAndAudioInputs =
      ConverterFormat.videoExtensions
      .union(ConverterFormat.audioExtensions)
      .union(ConverterFormat.animatedImageExtensions)
    #expect(Set(demuxerByExtension.keys) == videoAndAudioInputs)
    for (ext, demuxer) in demuxerByExtension {
      #expect(allowed.contains(demuxer), "\(ext) needs the \(demuxer) demuxer")
    }

    // Playlists, scripts and network containers disguised as media must stay refused.
    for forbidden in ["concat", "ffconcat", "hls", "applehttp", "dash", "rtsp", "sdp", "tee"] {
      #expect(!allowed.contains(forbidden))
    }
    #expect(!FFmpegRunner.inputFormatWhitelist.contains(" "))
  }

  @Test func buildArgumentsOmitsEnableDrefsForNonMovInputs() throws {
    let input = URL(filePath: "/tmp/song.wav")
    let output = URL(filePath: "/tmp/out/song.mp3")
    let args = try FFmpegRunner.buildArguments(input: input, to: .mp3, output: output)
    #expect(!args.contains("-enable_drefs"))
  }

  @Test func buildArgumentsCoversMP4M4AAndGIF() throws {
    let input = URL(filePath: "/tmp/video.mov")
    let mp4Args = try FFmpegRunner.buildArguments(
      input: input, to: .mp4, output: URL(filePath: "/tmp/out.mp4"))
    #expect(mp4Args.contains("libx264"))
    #expect(mp4Args.contains("mp4"))

    let m4aArgs = try FFmpegRunner.buildArguments(
      input: input, to: .m4a, output: URL(filePath: "/tmp/out.m4a"))
    #expect(m4aArgs.contains("aac"))
    #expect(m4aArgs.contains("ipod"))

    let gifArgs = try FFmpegRunner.buildArguments(
      input: input, to: .gif, output: URL(filePath: "/tmp/out.gif"))
    #expect(gifArgs.contains("gif"))
  }

  @Test func cancelAllKillsActiveProcessPromptly() async throws {
    let sleepPath =
      FileManager.default.isExecutableFile(atPath: "/bin/sleep")
      ? "/bin/sleep" : "/usr/bin/sleep"
    guard FileManager.default.isExecutableFile(atPath: sleepPath) else { return }

    let runner = FFmpegRunner()
    let task = Task {
      try await runner.runProcess(executable: sleepPath, arguments: ["60"])
    }
    for _ in 0..<20 {
      await Task.yield()
    }

    // The child sleeps for 60 s: returning in well under that proves SIGKILL, not a timeout.
    let started = ContinuousClock.now
    runner.cancelAll()
    await #expect(throws: CancellationError.self) {
      _ = try await task.value
    }
    #expect(started.duration(to: .now) < .seconds(10))
  }

  @Test func echildFromTheWaitIsReportedWithoutSignallingOrWaitingOnThePID() async throws {
    // Simulates a child reaped elsewhere (SIGCHLD ignored): the fake wait reaps it for real and
    // then answers ECHILD, exactly as the kernel would.
    let runner = FFmpegRunner { pid in
      var status: Int32 = 0
      _ = waitpid(pid, &status, 0)
      return (-1, ECHILD)
    }
    await #expect(
      throws: ConversionError.conversionFailed(
        "Could not wait for ffmpeg to finish (errno \(ECHILD)).")
    ) {
      _ = try await runner.runProcess(executable: "/bin/sh", arguments: ["-c", "exit 0"])
    }
  }

  @Test func waitPeekRetriesOnlyOnEINTR() {
    let script = Mutex<[(result: Int32, errnoValue: Int32)]>([(-1, EINTR), (-1, EINTR), (0, 0)])
    let calls = Mutex(0)
    let next: FFmpegChildWait.PeekAttempt = { _ in
      calls.withLock { $0 += 1 }
      return script.withLock { $0.isEmpty ? (-1, EINVAL) : $0.removeFirst() }
    }
    #expect(FFmpegChildWait.waitForExitWithoutReaping(pid: 1, peek: next) == .exited)
    #expect(calls.withLock { $0 } == 3)

    #expect(
      FFmpegChildWait.waitForExitWithoutReaping(pid: 1) { _ in (-1, ECHILD) }
        == .childUnavailable)
    #expect(
      FFmpegChildWait.waitForExitWithoutReaping(pid: 1) { _ in (-1, EPERM) }
        == .failed(errnoValue: EPERM))
  }

  #if os(macOS)
    /// Writes a shell script that starts a grandchild `sleep`, records its PID and waits, then runs
    /// it through `runner.runProcess` so the whole tree lives in one process group.
    private func startTreeWithGrandchild(
      runner: FFmpegRunner,
      in directory: URL
    ) async throws -> (task: Task<(exitCode: Int32, stderr: String), any Error>, grandchild: pid_t)
    {
      let pidFile = directory.appending(path: "grandchild.pid")
      // `trap '' TERM` makes only SIGKILL work, which is what the runner must send.
      let script = "trap '' TERM; /bin/sleep 60 & echo $! > '\(pidFile.path)'; wait"
      let task = Task {
        try await runner.runProcess(executable: "/bin/sh", arguments: ["-c", script])
      }

      var grandchild: pid_t?
      for _ in 0..<500 {
        if let text = try? String(contentsOf: pidFile, encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines),
          let parsed = pid_t(text), parsed > 0
        {
          grandchild = parsed
          break
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      let pid = try #require(grandchild, "the script never recorded its grandchild")
      #expect(kill(pid, 0) == 0)
      return (task, pid)
    }

    private func waitUntilGone(_ pid: pid_t) async throws -> Bool {
      for _ in 0..<300 {
        if kill(pid, 0) != 0 && errno == ESRCH { return true }
        try await Task.sleep(for: .milliseconds(10))
      }
      return false
    }

    private func makeTempDirectory(_ name: String) throws -> URL {
      let url = FileManager.default.temporaryDirectory
        .appending(component: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }

    @Test func cancelAllKillsActiveProcessGroupImmediately() async throws {
      let directory = try makeTempDirectory("fc-ffmpeg-pgroup")
      defer { try? FileManager.default.removeItem(at: directory) }

      let runner = FFmpegRunner()
      let (task, grandchild) = try await startTreeWithGrandchild(runner: runner, in: directory)

      // The child sleeps for 60 s: returning in well under that proves SIGKILL, not a timeout.
      let started = ContinuousClock.now
      runner.cancelAll()
      await #expect(throws: CancellationError.self) {
        _ = try await task.value
      }
      #expect(started.duration(to: .now) < .seconds(10))

      // The grandchild is in the same process group, so it must be gone too.
      #expect(try await waitUntilGone(grandchild))
    }

    @Test func cancellingTheTaskKillsTheGrandchildToo() async throws {
      let directory = try makeTempDirectory("fc-ffmpeg-taskcancel")
      defer { try? FileManager.default.removeItem(at: directory) }

      let runner = FFmpegRunner()
      let (task, grandchild) = try await startTreeWithGrandchild(runner: runner, in: directory)

      let started = ContinuousClock.now
      task.cancel()
      await #expect(throws: CancellationError.self) {
        _ = try await task.value
      }
      #expect(started.duration(to: .now) < .seconds(10))
      #expect(try await waitUntilGone(grandchild))
    }

    @Test func aFailedWaitKillsTheGroupAndReportsTheErrnoInsteadOfHanging() async throws {
      let directory = try makeTempDirectory("fc-ffmpeg-waitfail")
      defer { try? FileManager.default.removeItem(at: directory) }
      let pidFile = directory.appending(path: "grandchild.pid")
      let pidPath = pidFile.path

      // The fake `waitid` fails with EINVAL, but only once the grandchild exists.
      let runner = FFmpegRunner { _ in
        for _ in 0..<500 {
          if let text = try? String(contentsOfFile: pidPath, encoding: .utf8),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          {
            break
          }
          usleep(10_000)
        }
        return (-1, EINVAL)
      }
      // stderr is closed in the leader and kept away from the grandchild, so the runner's stderr
      // drain reaches EOF at once and the (fake) wait is what has to deal with a live process.
      let script =
        "trap '' TERM; /bin/sleep 60 2>/dev/null & echo $! > '\(pidPath)'; exec 2>&-; wait"

      let started = ContinuousClock.now
      await #expect(
        throws: ConversionError.conversionFailed(
          "Could not wait for ffmpeg to finish (errno \(EINVAL)).")
      ) {
        _ = try await runner.runProcess(executable: "/bin/sh", arguments: ["-c", script])
      }
      #expect(started.duration(to: .now) < .seconds(30))

      let text = try String(contentsOf: pidFile, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let grandchild = try #require(pid_t(text))
      #expect(try await waitUntilGone(grandchild))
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

      // The runner captures the child's stderr, so the probe reports there.
      let script = "if [ -e /dev/fd/\(sentinel) ]; then echo leaked >&2; else echo clean >&2; fi"
      let result = try await FFmpegRunner().runProcess(
        executable: "/bin/sh", arguments: ["-c", script])
      #expect(result.exitCode == 0)
      #expect(result.stderr == "clean")
    }
  #endif

  private func isFailure(_ result: Result<String, ConversionError>) -> Bool {
    if case .failure = result { return true }
    return false
  }
}
