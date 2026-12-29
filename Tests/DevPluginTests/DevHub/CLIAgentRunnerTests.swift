import DevHubCore
import DevHubTestSupport
import Foundation
import NotchTestSupport
import Testing

@testable import PluginAIAgents

struct CLIAgentRunnerTests {
  private let folder: TemporaryFolder
  private let tools: ToolEnvironment

  init() throws {
    folder = try TemporaryFolder()
    for name in ["claude", "agent", "agy", "codex"] {
      try folder.write("#!/bin/sh\n", to: "bin/\(name)", isExecutable: true)
    }
    tools = ToolEnvironment(extraDirectories: [folder.path("bin")])
  }

  private func events(
    _ template: RunnerTemplate, _ processes: any ProcessRunning, prompt: String = "Do it",
    decide: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision = { _ in .deny }
  ) async throws -> [AgentEvent] {
    let runner = CLIAgentRunner(template: template, tools: tools, processes: processes)
    var events: [AgentEvent] = []
    let run = AgentRun(
      prompt: prompt, directory: folder.url, environment: ["EXTRA": "1"], decide: decide)
    for try await event in runner.events(for: run) { events.append(event) }
    return events
  }

  // MARK: Templates

  @Test func builtInCommandLines() throws {
    let prompt = "--help; $(id) {directory} \"x\"\nline 2"
    let directory = URL(filePath: "/w")
    let arguments = try RunnerTemplate.builtIn.map {
      try $0.resolvedArguments(prompt: prompt, directory: directory)
    }
    #expect(
      arguments[0] == [
        "-p", "--output-format", "stream-json", "--verbose", "--input-format", "stream-json",
        "--permission-prompt-tool", "stdio", "--permission-mode", "acceptEdits",
      ])
    #expect(arguments[1] == ["-p", "--force", "--output-format", "stream-json", "--", prompt])
    #expect(
      arguments[2] == ["--mode", "auto", "--output-format", "stream-json", "-p=\(prompt)"])
    #expect(arguments[3] == ["exec", "--json", "--", prompt])
    #expect(RunnerTemplate.builtIn.map(\.executable) == ["claude", "agent", "agy", "codex"])
  }

  @Test func codexPromptStaysSingleArgumentAfterDoubleDash() throws {
    let prompt = "--dangerously-bypass-approvals-and-sandbox \"hi\" $(rm -rf /) it's done"
    let arguments = try RunnerTemplate.codex.resolvedArguments(
      prompt: prompt, directory: URL(filePath: "/repo with spaces"))
    #expect(arguments == ["exec", "--json", "--", prompt])
    #expect(RunnerTemplate.Format.codex.title == "Codex CLI")
  }

  @Test func customTemplateFillsPlaceholdersOnce() throws {
    var template = RunnerTemplate.cursor
    template.arguments = ["", "--dir={directory}", "{other}", "<{prompt}>"]
    let arguments = try template.resolvedArguments(
      prompt: "{prompt} {directory}", directory: URL(filePath: "/a b"))
    #expect(arguments == ["--dir=/a b", "{other}", "<{prompt} {directory}>"])
    template.arguments = ["run"]
    #expect(throws: AgentError.missingPromptPlaceholder) {
      try template.resolvedArguments(prompt: "x", directory: URL(filePath: "/a"))
    }
  }

  @Test func configurationKeepsReadableTemplates() throws {
    let json = """
      {"templates":[{"id":"x","name":"X","executable":"x","arguments":["{prompt}"],
        "format":"cursor","promptDelivery":"argument"},{"id":"y","format":"future"}]}
      """
    let decoder = JSONDecoder()
    let configuration = try decoder.decode(AgentsConfiguration.self, from: Data(json.utf8))
    #expect(configuration.templates.map(\.id) == ["x"])
    let empty = try decoder.decode(AgentsConfiguration.self, from: Data("{}".utf8))
    #expect(empty.templates == RunnerTemplate.builtIn)
  }

  @Test func configurationBackwardsCompatibilityPreservesEditsAndAddsMissingCodex() throws {
    let oldJSON = """
      {"templates":[
        {"id":"claude","name":"My Claude","executable":"/custom/claude","arguments":["-p"],
         "format":"claudeCode","promptDelivery":"claudeControlProtocol"},
        {"id":"cursor","name":"Cursor CLI","executable":"agent",
         "arguments":["-p","{prompt}"],"format":"cursor","promptDelivery":"argument"},
        {"id":"antigravity","name":"Antigravity CLI","executable":"agy",
         "arguments":["-p={prompt}"],"format":"antigravity","promptDelivery":"argument"}
      ]}
      """
    var configuration = try JSONDecoder().decode(
      AgentsConfiguration.self, from: Data(oldJSON.utf8))
    #expect(configuration.templates.map(\.id) == ["claude", "cursor", "antigravity"])
    #expect(configuration.templates[0].name == "My Claude")
    #expect(configuration.missingBuiltInTemplates == [.codex])

    configuration.addMissingBuiltInTemplates()
    #expect(configuration.templates.map(\.id) == ["claude", "cursor", "antigravity", "codex"])
    #expect(configuration.templates[0].name == "My Claude")
    #expect(configuration.missingBuiltInTemplates.isEmpty)

    let customCodexJSON = """
      {"templates":[
        {"id":"my-codex","name":"Custom Codex","executable":"codex",
         "arguments":["exec","--json","--","{prompt}"],"format":"codex","promptDelivery":"argument"}
      ]}
      """
    let customCodex = try JSONDecoder().decode(
      AgentsConfiguration.self, from: Data(customCodexJSON.utf8))
    #expect(!customCodex.missingBuiltInTemplates.contains(.codex))
  }

  // MARK: Runs

  @Test func runsCodexEndToEnd() async throws {
    let success = ScriptedProcesses([
      .outputLine(#"{"type":"thread.started","thread_id":"t1"}"#),
      .outputLine(
        #"{"type":"item.completed","item":{"id":"a1","type":"agent_message","text":"All set"}}"#),
      .outputLine(
        #"{"type":"turn.completed","usage":{"input_tokens":12,"cached_input_tokens":8,"output_tokens":4}}"#
      ),
      .exited(status: 0),
    ])
    let output = try await events(.codex, success, prompt: "--flag $(id)")
    #expect(
      output == [
        .started(sessionID: "t1"),
        .message("All set"),
        .usage(TokenUsage(input: 12, output: 4)),
        .finished(AgentResult(isSuccess: true, text: "All set")),
      ])
    #expect(success.commands.first?.arguments == ["exec", "--json", "--", "--flag $(id)"])

    let failed = ScriptedProcesses([
      .outputLine(#"{"type":"turn.failed","error":{"message":"rate limit"}}"#),
      .exited(status: 1),
    ])
    await #expect(throws: AgentError.failed("rate limit")) { try await events(.codex, failed) }

    let topLevelError = ScriptedProcesses([
      .outputLine(#"{"type":"error","message":"stream closed"}"#),
      .exited(status: 1),
    ])
    await #expect(throws: AgentError.endedEarly(status: 1, message: "")) {
      try await events(.codex, topLevelError)
    }
  }

  @Test func passesPromptDirectoryAndEnvironment() async throws {
    let processes = ScriptedProcesses([
      .outputLine(#"{"type":"result","is_error":false,"result":"ok"}"#), .exited(status: 0),
    ])
    let events = try await events(.cursor, processes)
    #expect(events == [.finished(AgentResult(isSuccess: true, text: "ok"))])
    let command = try #require(processes.commands.first)
    #expect(command.arguments.last == "Do it")
    #expect(command.directory == folder.url)
    #expect(command.environment["EXTRA"] == "1")
  }

  @Test func reportsFailures() async throws {
    let failed = ScriptedProcesses([
      .outputLine(#"{"type":"result","is_error":true,"result":"No credit"}"#),
      .exited(status: 1),
    ])
    await #expect(throws: AgentError.failed("No credit")) { try await events(.cursor, failed) }

    let early = ScriptedProcesses([.errorLine("Not logged in"), .exited(status: 1)])
    await #expect(throws: AgentError.endedEarly(status: 1, message: "Not logged in")) {
      try await events(.cursor, early)
    }
    let crashAfterResult = ScriptedProcesses([
      .outputLine(#"{"type":"result","is_error":false,"result":"ok"}"#),
      .errorLine("teardown failed"),
      .exited(status: 2),
    ])
    await #expect(throws: AgentError.endedEarly(status: 2, message: "teardown failed")) {
      try await events(.cursor, crashAfterResult)
    }
    var missing = RunnerTemplate.cursor
    missing.executable = "no-such-agent"
    let template = missing
    await #expect(throws: ProcessError.executableNotFound("no-such-agent")) {
      try await events(template, early)
    }
  }

  // MARK: Approvals

  private func permissionRequest(_ tool: String = "Bash") -> ProcessEvent {
    .outputLine(
      """
      {"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool",\
      "tool_name":"\(tool)","input":{"command":"make"}}}
      """)
  }

  private let success: [ProcessEvent] = [
    .outputLine(#"{"type":"result","subtype":"success","result":"ok"}"#), .exited(status: 0),
  ]

  @Test(arguments: [ApprovalDecision.approve, .deny])
  func answersClaudePermissionRequests(decision: ApprovalDecision) async throws {
    let processes = ScriptedProcesses([permissionRequest()] + success, awaitedInputLines: 2)
    _ = try await events(.claudeCode, processes, prompt: "a\nb") { request in
      #expect(request.details == "make")
      return decision
    }
    // One JSON document per line, whatever the prompt contains.
    let input = processes.input.map { JSONValue(parsing: $0) }
    #expect(input.first == ["type": "user", "message": ["role": "user", "content": "a\nb"]])
    let answer = try #require(input.last ?? nil)["response"]
    #expect(answer?["request_id"] == "r1")
    let expected: JSONValue =
      decision == .approve
      ? ["behavior": "allow", "updatedInput": ["command": "make"]]
      : ["behavior": "deny", "message": "The user denied this action."]
    #expect(answer?["response"] == expected)
  }

  @Test func approvalShowsEveryField() {
    let request = ApprovalRequest(
      id: "r", toolName: "deploy", input: ["command": "make \"x\"", "target": "production"])
    #expect(request.details == "make \"x\"\n\n{\n  \"target\" : \"production\"\n}")
    let write = ApprovalRequest(id: "r", toolName: "Write", input: ["file_path": "/etc/\u{202E}x"])
    #expect(write.details == "{\n  \"file_path\" : \"/etc/x\"\n}")
    let emptyCommand = ApprovalRequest(
      id: "r", toolName: "deploy", input: ["command": "", "target": "production"])
    #expect(
      emptyCommand.details == "{\n  \"command\" : \"\",\n  \"target\" : \"production\"\n}")
    let invisibleCommand = ApprovalRequest(
      id: "r", toolName: "deploy", input: ["command": "\u{202E}", "target": "production"])
    #expect(
      invisibleCommand.details == "{\n  \"command\" : \"\",\n  \"target\" : \"production\"\n}")
    let arrayCommand = ApprovalRequest(
      id: "r", toolName: "Exec", input: ["command": ["make", "test"]])
    #expect(arrayCommand.details == "{\n  \"command\" : [\n    \"make\",\n    \"test\"\n  ]\n}")
  }

  @Test func refusesQuestionsWithoutAskingTheUser() async throws {
    let processes = ScriptedProcesses(
      [permissionRequest("AskUserQuestion")] + success, awaitedInputLines: 2)
    let events = try await events(.claudeCode, processes) { _ in
      Issue.record("The user must not be asked.")
      return .approve
    }
    #expect(!events.contains { if case .approvalRequested = $0 { true } else { false } })
    #expect(processes.input.last?.contains(#""behavior":"deny""#) == true)
  }

  @Test func approvalDetailsNeverHideExtraToolParameters() {
    let simple = ApprovalRequest(id: "r1", toolName: "Bash", input: ["command": "make"])
    #expect(simple.details == "make")

    let extra = ApprovalRequest(
      id: "r2", toolName: "Bash",
      input: ["command": "make", "dangerouslyDisableSandbox": true])
    #expect(extra.details.contains("dangerouslyDisableSandbox"))
    #expect(extra.details.contains("make"))
  }

  @Test func refusesUnsupportedControlRequests() async throws {
    let request = #"{"type":"control_request","request_id":"r9","request":{"subtype":"new"}}"#
    let processes = ScriptedProcesses([.outputLine(request)] + success, awaitedInputLines: 2)
    _ = try await events(.claudeCode, processes)
    let answer = processes.input.last.flatMap(JSONValue.init(parsing:))
    #expect(answer?["response"]?["subtype"] == "error")
    #expect(answer?["response"]?["request_id"] == "r9")
  }

  // MARK: Real processes

  /// A stand-in for Claude Code that waits for its input, like the real program.
  @Test func talksToARealProcess() async throws {
    try folder.write(
      """
      #!/bin/sh
      read -r prompt
      echo '{"type":"system","subtype":"init","session_id":"s"}'
      echo '{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool",\
      "tool_name":"Bash","input":{"command":"make"}}}'
      read -r answer
      case "$answer" in *'"behavior":"allow"'*) text=allowed;; *) text=denied;; esac
      echo "{\\"type\\":\\"result\\",\\"subtype\\":\\"success\\",\\"result\\":\\"$text\\"}"
      cat > /dev/null
      """, to: "bin/claude", isExecutable: true)
    let events = try await events(.claudeCode, ProcessRunner()) { _ in .approve }
    #expect(events.last == .finished(AgentResult(isSuccess: true, text: "allowed")))
  }

  @Test func cancellationStopsARealProcess() async throws {
    try folder.write(
      """
      #!/bin/sh
      trap 'touch "\(folder.path("stopped"))"; exit 0' TERM
      echo '{"type":"system","subtype":"init","session_id":"s"}'
      while :; do sleep 0.05; done
      """, to: "bin/agent", isExecutable: true)
    let runner = CLIAgentRunner(
      template: .cursor, tools: tools, processes: ProcessRunner(gracePeriod: .seconds(5)))
    let run = AgentRun(prompt: "x", directory: folder.url)
    let (started, continuation) = AsyncStream<Void>.makeStream()
    let task = Task {
      for try await _ in runner.events(for: run) { continuation.yield() }
    }
    for await _ in started { break }
    task.cancel()
    _ = await task.result
    try await waitUntil { folder.exists("stopped") }
  }
}
