import Foundation
import Testing

@testable import PluginVoiceCapture

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

struct VoiceCaptureWhisperTests {
  @Test func argvBuilderBuildsDirectArrayAndValidatesPaths() throws {
    let argv = try WhisperArgvBuilder.buildArgv(
      executablePath: "/opt/homebrew/Cellar/whisper-cpp/1.0/bin/whisper-cli",
      modelPath: "/Users/test/models/ggml-base.bin",
      wavPath: "/tmp/capture.wav",
      language: .polish
    )
    #expect(
      argv == [
        "/opt/homebrew/Cellar/whisper-cpp/1.0/bin/whisper-cli",
        "-m", "/Users/test/models/ggml-base.bin",
        "-f", "/tmp/capture.wav",
        "-l", "pl",
        "--no-timestamps",
        "--no-prints",
      ])

    #expect(throws: WhisperArgvBuilder.PathError.notAbsolute) {
      try WhisperArgvBuilder.validatePath("whisper-cli")
    }
    #expect(throws: WhisperArgvBuilder.PathError.containsUnsafeCharacter) {
      try WhisperArgvBuilder.validatePath("/usr/bin/foo\nbar")
    }
    #expect(throws: WhisperArgvBuilder.PathError.containsUnsafeCharacter) {
      try WhisperArgvBuilder.validatePath("/usr/bin/foo\0bar")
    }
    #expect(throws: WhisperArgvBuilder.PathError.invalidModelExtension) {
      try WhisperArgvBuilder.validateModelPath("/tmp/model.txt")
    }
  }

  @Test func outputParserStripsNoiseAndPreservesPolishDiacritics() throws {
    let raw = Data(
      """
      [BLANK_AUDIO]
      [00:00:00.000 --> 00:00:02.000]  Przypomnij mi jutro o żółtej książce
      (silence)
      """.utf8
    )
    let parsed = try WhisperOutputParser.parse(data: raw)
    #expect(parsed == "Przypomnij mi jutro o żółtej książce")

    #expect(throws: VoiceCaptureError.emptyTranscript) {
      try WhisperOutputParser.parse(data: Data("[BLANK_AUDIO]\n(silence)\n".utf8))
    }

    let oversized = Data(repeating: 65, count: WhisperOutputParser.maximumOutputBytes + 1)
    #expect(throws: VoiceCaptureError.whisperOutputTooLarge) {
      try WhisperOutputParser.parse(data: oversized)
    }
  }

  @Test func tempWAVUsesPrivatePermissionsValidHeaderAndCleansUp() throws {
    let (handle, fd) = try WhisperTempFileManager.createTempWAV()
    defer { handle.cleanup() }

    // Directory is 0700 and WAV is 0600.
    var dirStat = stat()
    #expect(stat(handle.directoryURL.path, &dirStat) == 0)
    #expect((dirStat.st_mode & 0o777) == 0o700)

    var fileStat = stat()
    #expect(fstat(fd, &fileStat) == 0)
    #expect((fileStat.st_mode & 0o777) == 0o600)

    let pcm = Data(repeating: 0, count: 3200)
    let wrote = pcm.withUnsafeBytes { bytes in
      WhisperTempFileManager.writeAll(fd: fd, buffer: bytes.baseAddress!, count: bytes.count)
    }
    #expect(wrote)
    #expect(WhisperTempFileManager.finalizeWAV(fd: fd, pcmByteCount: UInt32(pcm.count)))
    close(fd)

    let wavData = try Data(contentsOf: handle.wavURL)
    #expect(wavData.count == 44 + pcm.count)
    #expect(String(data: wavData[0..<4], encoding: .ascii) == "RIFF")
    #expect(String(data: wavData[8..<12], encoding: .ascii) == "WAVE")

    handle.cleanup()
    #expect(!FileManager.default.fileExists(atPath: handle.wavURL.path))
    #expect(!FileManager.default.fileExists(atPath: handle.directoryURL.path))
  }

  @Test func validateRegularFileRejectsSymlinkDirectoryAndWritableFile() throws {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "voice-validate-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let regular = tempDir.appendingPathComponent("model.bin")
    try Data([1, 2, 3, 4]).write(to: regular)
    _ = chmod(regular.path, 0o644)
    try WhisperTempFileManager.validateRegularFile(path: regular.path, requireExecutable: false)

    let link = tempDir.appendingPathComponent("link.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)
    #expect(throws: WhisperTempFileManager.ValidationError.symlinkRejected) {
      try WhisperTempFileManager.validateRegularFile(path: link.path, requireExecutable: false)
    }

    #expect(throws: WhisperTempFileManager.ValidationError.notRegularFile) {
      try WhisperTempFileManager.validateRegularFile(path: tempDir.path, requireExecutable: false)
    }

    _ = chmod(regular.path, 0o666)
    #expect(throws: WhisperTempFileManager.ValidationError.writableByOthers) {
      try WhisperTempFileManager.validateRegularFile(path: regular.path, requireExecutable: false)
    }
  }

  #if os(macOS)
    @Test func processRunnerExecutesDirectArgvWithoutShell() async throws {
      let runner = WhisperProcessRunner()
      let output = try await runner.run(argv: ["/bin/echo", "hello; $(whoami)"])
      let text = String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .newlines)
      #expect(output.exitCode == 0)
      #expect(text == "hello; $(whoami)")
    }

    @Test func processRunnerPreservesFullStdoutOnRepeatedFastExitsAndLargeOutput() async throws {
      let runner = WhisperProcessRunner()
      // Repeated fast-exit check locks down the wakePipe vs EOF drain race.
      for i in 0..<20 {
        let marker = "voice-fast-exit-\(i)"
        let out = try await runner.run(argv: ["/bin/echo", marker])
        let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .newlines)
        #expect(out.exitCode == 0)
        #expect(text == marker)
      }

      // Multi-chunk (>16 KiB) stdout check via /usr/bin/printf (direct argv, no shell).
      let payload = String(repeating: "a", count: 24_000)
      let largeOut = try await runner.run(argv: ["/usr/bin/printf", "%s", payload])
      #expect(largeOut.exitCode == 0)
      #expect(largeOut.stdout.count == payload.utf8.count)
      #expect(String(decoding: largeOut.stdout, as: UTF8.self) == payload)
    }

    @Test func processRunnerKillsProcessGroupOnImmediateStop() async {
      let runner = WhisperProcessRunner()
      let task = Task {
        try await runner.run(argv: ["/bin/sleep", "60"], timeout: 60)
      }
      await Task.yield()
      // Give spawn a moment, then cancel/kill synchronously.
      runner.killImmediately()
      task.cancel()
      do {
        _ = try await task.value
        Issue.record("Expected sleep process to be cancelled")
      } catch is CancellationError {
        // Expected
      } catch {
        // Also acceptable if spawn failed race during immediate cancel
      }
    }
  #endif
}
