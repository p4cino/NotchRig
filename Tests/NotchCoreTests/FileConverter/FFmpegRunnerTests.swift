import Foundation
import Testing

@testable import PluginFileConverter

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

  @Test func cancelAllKillsActiveProcessGroupImmediately() async throws {
    let sleepPath =
      FileManager.default.isExecutableFile(atPath: "/bin/sleep")
      ? "/bin/sleep" : "/usr/bin/sleep"
    guard FileManager.default.isExecutableFile(atPath: sleepPath) else { return }

    let runner = FFmpegRunner()
    let task = Task {
      try await runner.runProcess(executable: sleepPath, arguments: ["30"])
    }

    // Wait briefly until the process launches, then trigger synchronous cancelAll().
    for _ in 0..<20 {
      await Task.yield()
    }
    runner.cancelAll()

    await #expect(throws: CancellationError.self) {
      _ = try await task.value
    }
  }

  private func isFailure(_ result: Result<String, ConversionError>) -> Bool {
    if case .failure = result { return true }
    return false
  }
}
