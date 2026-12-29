import Foundation
import NotchTestSupport
import Testing

@testable import DevHubCore

/// Runs real programs that exist on both macOS and Linux.
struct ProcessRunnerTests {
  private let runner = ProcessRunner(gracePeriod: .milliseconds(200))
  private let tools = ToolEnvironment()

  /// The scripts below are fixtures. The app itself never starts a shell.
  private func script(_ text: String, _ arguments: String...) throws -> ProcessCommand {
    try tools.command("sh", ["-c", text, "sh"] + arguments)
  }

  @Test func argumentsAreNeverEvaluated() async throws {
    let arguments = ["$(touch /tmp/pwned)", "; ls", "`id`", "a b", "*", "'\"", "zażółć", "-n"]
    let output = try await runner.output(
      of: tools.command("printf", ["%s\\n"] + arguments))
    #expect(output.components(separatedBy: "\n") == arguments)
  }

  @Test func refusesInvalidCommands() async throws {
    let nul = try tools.command("printf", ["a\0b"])
    await #expect(throws: ProcessError.self) { try await runner.result(of: nul) }
    let long = String(repeating: "x", count: ProcessCommand.maximumArgumentBytes)
    let tooLong = try tools.command("printf", [long])
    await #expect(throws: ProcessError.self) { try await runner.result(of: tooLong) }
    let missing = ProcessCommand(
      executable: URL(filePath: "/missing/tool"), arguments: [], environment: [:])
    await #expect(throws: ProcessError.self) { try await runner.result(of: missing) }
    let nulExecutable = ProcessCommand(
      executable: URL(filePath: "/bin/sh\0x"), arguments: [], environment: [:])
    await #expect(throws: ProcessError.self) { try await runner.result(of: nulExecutable) }
    let nulDirectory = ProcessCommand(
      executable: try tools.locate("printf"), arguments: [],
      directory: URL(filePath: "/tmp\0x"), environment: [:])
    await #expect(throws: ProcessError.self) { try await runner.result(of: nulDirectory) }
    let badEnvKey = ProcessCommand(
      executable: try tools.locate("printf"), arguments: [], environment: ["A=B": "1"])
    await #expect(throws: ProcessError.self) { try await runner.result(of: badEnvKey) }
    let badEnvValue = ProcessCommand(
      executable: try tools.locate("printf"), arguments: [], environment: ["A": "1\02"])
    await #expect(throws: ProcessError.self) { try await runner.result(of: badEnvValue) }
  }

  @Test func separatesStreamsAndReportsStatus() async throws {
    let result = try await runner.result(of: script("echo out; echo err >&2; printf last; exit 3"))
    #expect(result == ProcessResult(status: 3, output: "out\nlast", errorOutput: "err"))
    await #expect(throws: ProcessError.failed(program: "sh", status: 3, message: "broken")) {
      try await runner.output(of: script("echo broken >&2; exit 3"))
    }
  }

  @Test func inheritsNothingImplicitly() async throws {
    let command = ProcessCommand(
      executable: try tools.locate("env"), arguments: [], environment: ["ONLY": "this"])
    let output = try await runner.output(of: command)
    #expect(output.contains("ONLY=this"))
    #expect(!output.contains("HOME="))
  }

  @Test func deliversLargeOutputCompletely() async throws {
    let output = try await runner.output(
      of: script("i=0; while [ $i -lt 20000 ]; do echo line$i; i=$((i+1)); done"))
    let lines = output.split(separator: "\n")
    #expect(lines.count == 20_000)
    #expect(lines.last == "line19999")
  }

  @Test func streamsInputUntilItEnds() async throws {
    let (input, continuation) = AsyncStream<Data>.makeStream()
    continuation.yield(Data("one\n".utf8))
    var lines: [String] = []
    for try await event in runner.events(of: try tools.command("cat", []), input: input) {
      guard case .outputLine(let line) = event else { continue }
      lines.append(line)
      if line == "one" {
        continuation.yield(Data("two\n".utf8))
        continuation.finish()
      }
    }
    #expect(lines == ["one", "two"])
  }

  @Test func survivesAProgramThatIgnoresItsInput() async throws {
    let (input, continuation) = AsyncStream<Data>.makeStream()
    continuation.yield(Data(repeating: 0x61, count: 1_000_000))
    var status: Int32?
    for try await event in runner.events(of: try script("exit 0"), input: input) {
      if case .exited(let code) = event { status = code }
    }
    continuation.finish()
    #expect(status == 0)
  }

  #if os(macOS)
    // Foundation on Linux reports an exit only after the program's background children have
    // ended too, with or without pipes.
    @Test func doesNotWaitForABackgroundProcessHoldingThePipe() async throws {
      let duration = try await ContinuousClock().measure {
        _ = try await runner.output(of: script("sleep 30 & echo done"))
      }
      #expect(duration < .seconds(15))
    }
  #endif

  // MARK: Cancellation

  /// The processes a script printed the IDs of. On macOS their exits are watched through a kqueue
  /// that is registered while they are alive, so the test waits for the exit itself and not for
  /// the system to reap an orphan's zombie. Elsewhere it polls, because no such event exists.
  private final class PrintedProcesses: Sendable {
    let pids: [Int32]
    #if canImport(Darwin)
      private let exits: [ChildProcessEvents.ExitWatch]
    #endif

    init(_ line: String) {
      pids = line.split(separator: " ").compactMap { Int32($0) }
      #if canImport(Darwin)
        exits = pids.compactMap { ChildProcessEvents.ExitWatch(pid: $0) }
      #endif
    }

    func waitUntilGone() async throws {
      #if canImport(Darwin)
        #expect(exits.count == pids.count, "every process has to be watchable")
        for exit in exits { #expect(await exit.waitForExit()) }
      #else
        try await waitUntil { !pids.contains(where: Self.isAlive) }
      #endif
    }

    #if !canImport(Darwin)
      private static func isAlive(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 else { return false }
        // A container without an init process may never reap an orphan that has already ended.
        let stat = (try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8)) ?? ""
        return stat.split(separator: ")").last?.hasPrefix(" Z") != true
      }
    #endif
  }

  /// Cancels a script that prints process IDs, and returns those processes.
  private func cancelAfterStart(_ command: ProcessCommand) async throws -> PrintedProcesses {
    let (started, continuation) = AsyncStream<String>.makeStream()
    let task = Task {
      for try await event in runner.events(of: command, input: nil) {
        if case .outputLine(let line) = event { continuation.yield(line) }
      }
      try Task.checkCancellation()
    }
    var line: String?
    for await text in started {
      line = text
      break
    }
    // Watched before the cancellation, while the processes are certainly alive.
    let printed = PrintedProcesses(try #require(line))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    return printed
  }

  @Test func cancellationStopsTheProgramAndItsChildren() async throws {
    let printed = try await cancelAfterStart(
      script("sleep 60 & echo $$ $!; wait"))
    #expect(printed.pids.count == 2)
    try await printed.waitUntilGone()
  }

  @Test func cancellationKillsAProgramThatIgnoresTermination() async throws {
    let printed = try await cancelAfterStart(
      script("trap '' TERM; echo $$; while :; do sleep 1; done"))
    #expect(printed.pids.count == 1)
    try await printed.waitUntilGone()
  }

  @Test func cancelledTaskStartsNothing() async throws {
    let folder = try TemporaryFolder()
    let command = try tools.command("touch", [folder.path("started")])
    let task = Task {
      while !Task.isCancelled { await Task.yield() }
      _ = try await runner.output(of: command)
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!folder.exists("started"))
  }

  // MARK: Lines

  @Test func splitsLinesAcrossChunksAndCharacters() {
    var splitter = LineSplitter()
    let bytes = Data("zażółć\r\n\nend".utf8)
    var lines: [String] = []
    for byte in bytes { lines += splitter.append(Data([byte])) }
    #expect(lines == ["zażółć", ""])
    #expect(splitter.finish() == "end")
    #expect(splitter.finish() == nil)
  }

  @Test func dropsOnlyTheOverlongLine() {
    var splitter = LineSplitter(limit: 5)
    #expect(splitter.append(Data("ok\n123".utf8)) == ["ok"])
    #expect(splitter.append(Data("456789".utf8)) == [])
    #expect(splitter.append(Data("0\nnext\n".utf8)) == ["next"])
  }

  // MARK: Tool lookup

  @Test func findsToolsInExtraFoldersFirst() throws {
    let folder = try TemporaryFolder()
    try folder.write("#!/bin/sh\n", to: "bin/git", isExecutable: true)
    try folder.write("text", to: "bin/not-executable")
    #expect(try folder.names(in: "bin") == ["git", "not-executable"])
    let tools = ToolEnvironment(
      extraDirectories: [folder.path("bin")], inherited: ["PATH": "relative:.:/usr/bin"])
    #expect(try tools.locate("git").path(percentEncoded: false) == folder.path("bin/git"))
    #expect(!tools.searchPath.contains("relative"))
    #expect(!tools.searchPath.contains("."))
    #expect(throws: ProcessError.executableNotFound("not-executable")) {
      try tools.locate("not-executable")
    }
    #expect(throws: ProcessError.executableNotFound("../git")) { try tools.locate("../git") }
    #expect(throws: ProcessError.executableNotFound("")) { try tools.locate("") }
    let nulTool = "\(folder.path("bin/git"))\0ignored"
    #expect(throws: ProcessError.executableNotFound(nulTool)) { try tools.locate(nulTool) }
  }

  @Test func dropsVariablesThatRedirectGit() {
    let tools = ToolEnvironment(inherited: [
      "GIT_DIR": "/x", "GIT_CONFIG_COUNT": "1", "GIT_SSH_COMMAND": "ssh", "HOME": "/h",
    ])
    #expect(tools.variables["GIT_DIR"] == nil)
    #expect(tools.variables["GIT_CONFIG_COUNT"] == nil)
    #expect(tools.variables["GIT_SSH_COMMAND"] == "ssh")
    #expect(tools.variables["HOME"] == "/h")
  }
}
