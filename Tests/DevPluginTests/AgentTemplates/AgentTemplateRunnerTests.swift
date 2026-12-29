import DevHubCore
import DevHubTestSupport
import Foundation
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginAIAgents

/// A program that never ends by itself. Records that it was told to stop.
final class AgentTemplateHangingProcesses: ProcessRunning {
  private let log = Mutex((commands: [ProcessCommand](), isTerminated: false))

  var commands: [ProcessCommand] { log.withLock { $0.commands } }
  var isTerminated: Bool { log.withLock { $0.isTerminated } }

  func events(
    of command: ProcessCommand, input: AsyncStream<Data>?
  ) -> AsyncThrowingStream<ProcessEvent, any Error> {
    log.withLock { $0.commands.append(command) }
    return AsyncThrowingStream { continuation in
      let task = Task {
        continuation.yield(.outputLine("working"))
        try? await Task.sleep(for: .seconds(3600))
        continuation.finish()
      }
      continuation.onTermination = { _ in
        self.log.withLock { $0.isTerminated = true }
        task.cancel()
      }
    }
  }
}

struct AgentTemplateRunnerTests {
  private let folder: TemporaryFolder
  private let tool: String
  private let inherited: [String: String]

  init() throws {
    folder = try TemporaryFolder()
    try folder.write("#!/bin/sh\n", to: "bin/tool", isExecutable: true)
    tool = folder.path("bin/tool")
    inherited = [
      "PATH": "/usr/bin", "HOME": "/Users/x", "USER": "x", "LANG": "en_US.UTF-8",
      "ANTHROPIC_API_KEY": "sk-secret", "AWS_SECRET_ACCESS_KEY": "aws-secret",
      "MY_HOST": "example.test", "GIT_DIR": "/elsewhere", "DYLD_INSERT_LIBRARIES": "/evil.dylib",
    ]
  }

  private func runner(
    _ processes: any ProcessRunning, environment: [String] = [],
    arguments: [String] = ["--", "{prompt}"]
  ) throws -> CustomAgentRunner {
    let definition = CustomAgentDefinition(
      id: "t", name: "T", executable: tool, arguments: arguments, environmentNames: environment)
    let command = try CustomAgentRenderer.render(
      definition,
      values: AgentTemplateValues(ticket: nil, prompt: "--do it\n$(x)", worktree: folder.path("w")))
    return CustomAgentRunner(
      command: command, tools: ToolEnvironment(inherited: inherited), processes: processes)
  }

  private func collect(
    _ runner: CustomAgentRunner, environment: [String: String] = [:]
  ) async throws -> [AgentEvent] {
    var events: [AgentEvent] = []
    let run = AgentRun(prompt: "ignored", directory: folder.url, environment: environment)
    for try await event in runner.events(for: run) { events.append(event) }
    return events
  }

  @Test func launchesTheRenderedArgumentsDirectlyWithoutInput() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    _ = try await collect(try runner(processes))
    let command = try #require(processes.commands.first)
    #expect(command.executable.path(percentEncoded: false) == tool)
    #expect(command.arguments == ["--", "--do it\n$(x)"])
    #expect(command.directory == folder.url)
    #expect(processes.input.isEmpty)
  }

  @Test func theProgramGetsABasicEnvironmentAndOnlyTheNamesTheUserListed() async throws {
    let none = ScriptedProcesses([.exited(status: 0)])
    _ = try await collect(try runner(none))
    #expect(
      try #require(none.commands.first).environment == [
        "PATH": try #require(ToolEnvironment(inherited: inherited).variables["PATH"]),
        "HOME": "/Users/x", "USER": "x", "LANG": "en_US.UTF-8",
      ])

    let listed = ScriptedProcesses([.exited(status: 0)])
    _ = try await collect(try runner(listed, environment: ["MY_HOST", "NOT_SET", "GIT_DIR"]))
    let environment = try #require(listed.commands.first).environment
    #expect(environment["MY_HOST"] == "example.test")
    #expect(environment["NOT_SET"] == nil)
    // Git's redirecting variables are removed by the tool environment before anything is passed.
    #expect(environment["GIT_DIR"] == nil)
    #expect(environment["ANTHROPIC_API_KEY"] == nil)
    #expect(environment["AWS_SECRET_ACCESS_KEY"] == nil)
    #expect(environment["DYLD_INSERT_LIBRARIES"] == nil)
  }

  @Test func theCallersEnvironmentWinsOverThePassedNames() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    _ = try await collect(
      try runner(processes, environment: ["MY_HOST"]),
      environment: ["MY_HOST": "forced", "GIT_CONFIG_COUNT": "1"])
    let environment = try #require(processes.commands.first).environment
    #expect(environment["MY_HOST"] == "forced")
    #expect(environment["GIT_CONFIG_COUNT"] == "1")
  }

  @Test func outputLinesAreProgressAndTheLastOnesAreTheAnswer() async throws {
    let processes = ScriptedProcesses([
      .outputLine("first"), .outputLine("   "), .errorLine("warning: x"),
      .outputLine("\u{1B}[31mlast\u{202E}"), .exited(status: 0),
    ])
    let events = try await collect(try runner(processes))
    #expect(
      events == [
        .started(sessionID: ""), .message("first"), .diagnostic("warning: x"), .message("[31mlast"),
        .finished(AgentResult(isSuccess: true, text: "first\n[31mlast")),
      ])
  }

  @Test func aFailureStatusEndsTheRunWithTheErrorOutput() async throws {
    let processes = ScriptedProcesses([.errorLine("no credit"), .exited(status: 3)])
    await #expect(throws: AgentError.endedEarly(status: 3, message: "no credit")) {
      try await collect(try runner(processes))
    }
    let silent = ScriptedProcesses([.outputLine("x")])
    await #expect(throws: AgentError.endedEarly(status: -1, message: "")) {
      try await collect(try runner(silent))
    }
  }

  @Test func aMissingProgramFailsBeforeAnythingStarts() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let definition = CustomAgentDefinition(id: "t", name: "T", executable: folder.path("bin/gone"))
    let command = try CustomAgentRenderer.render(
      definition, values: AgentTemplateValues(ticket: nil, prompt: "p", worktree: "/w"))
    let runner = CustomAgentRunner(
      command: command, tools: ToolEnvironment(inherited: inherited), processes: processes)
    await #expect(throws: ProcessError.executableNotFound(folder.path("bin/gone"))) {
      try await collect(runner)
    }
    #expect(processes.commands.isEmpty)
    // A file that is not executable is refused too.
    try folder.write("data", to: "bin/plain")
    let plain = CustomAgentRunner(
      command: RenderedAgentCommand(
        executable: folder.path("bin/plain"), arguments: [], environmentNames: [], directory: "/w",
        cutPlaceholders: []),
      tools: ToolEnvironment(inherited: inherited), processes: processes)
    await #expect(throws: ProcessError.executableNotFound(folder.path("bin/plain"))) {
      try await collect(plain)
    }
    #expect(processes.commands.isEmpty)
  }

  @Test func cancellingStopsTheProgram() async throws {
    let processes = AgentTemplateHangingProcesses()
    let runner = try runner(processes)
    let run = AgentRun(prompt: "x", directory: folder.url)
    let consumer = Task {
      for try await _ in runner.events(for: run) {}
    }
    while processes.commands.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    consumer.cancel()
    _ = try? await consumer.value
    while !processes.isTerminated { try await Task.sleep(for: .milliseconds(5)) }
    #expect(processes.isTerminated)
  }

  @Test func aCancelledRunNeverLaunches() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let runner = try runner(processes)
    let run = AgentRun(prompt: "x", directory: folder.url)
    let consumer = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      for try await _ in runner.events(for: run) {}
    }
    _ = try? await consumer.value
    #expect(processes.commands.isEmpty)
  }

  @Test func genericDecoderBoundsWhatItKeeps() {
    var decoder = GenericLineDecoder()
    for index in 0..<100 { _ = decoder.events(from: "line \(index)") }
    let lines = decoder.result.text.split(separator: "\n")
    #expect(lines.count == GenericLineDecoder.answerLines)
    #expect(lines.last == "line 99")
    let long = decoder.events(from: String(repeating: "x", count: 100_000))
    #expect(long.count == 1)
    if case .message(let text) = long[0] {
      #expect(text.count <= GenericLineDecoder.maximumLineLength + 1)
    }
    #expect(decoder.result.text.count <= GenericLineDecoder.maximumAnswerLength + 1)
  }
}
