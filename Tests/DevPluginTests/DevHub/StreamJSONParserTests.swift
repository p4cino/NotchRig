import DevHubCore
import Testing

@testable import PluginAIAgents

struct StreamJSONParserTests {
  private func parse(_ format: RunnerTemplate.Format, _ lines: [String]) -> [AgentEvent] {
    var parser = StreamJSONParser(format: format)
    return lines.flatMap { parser.events(from: $0) }
  }

  @Test func parsesClaudeCode() {
    let events = parse(
      .claudeCode,
      [
        #"{"type":"system","subtype":"init","session_id":"s1","tools":[]}"#,
        #"{"type":"system","subtype":"hook_started"}"#,
        """
        {"type":"assistant","message":{"content":[{"type":"thinking","thinking":"…"},\
        {"type":"text","text":"Reading"},\
        {"type":"tool_use","name":"Bash","input":{"command":"swift test","description":"Test"}}]}}
        """,
        """
        {"type":"user","message":{"content":[{"type":"tool_result","is_error":true,\
        "content":[{"type":"text","text":"exit 1"}]}]}}
        """,
        """
        {"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool",\
        "tool_name":"Write","input":{"file_path":"a"}}}
        """,
        #"{"type":"control_cancel_request","request_id":"r1"}"#,
        """
        {"type":"result","subtype":"success","is_error":false,"result":"Done","usage":\
        {"input_tokens":1,"cache_read_input_tokens":2,"output_tokens":3}}
        """,
      ])
    #expect(
      events == [
        .started(sessionID: "s1"),
        .message("Reading"),
        .toolUse(name: "Bash", summary: "swift test"),
        .diagnostic("Tool failed: exit 1"),
        .approvalRequested(
          ApprovalRequest(id: "r1", toolName: "Write", input: ["file_path": "a"])),
        .approvalWithdrawn(id: "r1"),
        .usage(TokenUsage(input: 3, output: 3)),
        .finished(AgentResult(isSuccess: true, text: "Done")),
      ])
  }

  @Test func reportsClaudeFailure() {
    let line = #"{"type":"result","subtype":"error_max_turns","errors":["Too many turns"]}"#
    #expect(
      parse(.claudeCode, [line]).last
        == .finished(AgentResult(isSuccess: false, text: "Too many turns")))
  }

  @Test func saturatesOversizedTokenCounts() {
    let max = Int.max
    let line = """
      {"type":"result","subtype":"success","is_error":false,"result":"ok","usage":\
      {"input_tokens":\(max),"cache_read_input_tokens":10,"output_tokens":5}}
      """
    let usage = parse(.claudeCode, [line]).compactMap {
      if case .usage(let value) = $0 { value } else { nil }
    }.first
    #expect(usage == TokenUsage(input: .max, output: 5))
    #expect(usage?.total == .max)
  }

  @Test func parsesCursor() {
    let events = parse(
      .cursor,
      [
        #"{"type":"system","subtype":"init","session_id":"c1"}"#,
        #"{"type":"user","message":{"content":[{"type":"text","text":"prompt"}]}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hi"}]}}"#,
        """
        {"type":"tool_call","subtype":"started","tool_call":\
        {"readToolCall":{"args":{"path":"README.md"}}}}
        """,
        #"{"type":"tool_call","subtype":"completed","tool_call":{"readToolCall":{}}}"#,
        """
        {"type":"tool_call","subtype":"started","tool_call":\
        {"function":{"name":"search","arguments":"{\\"query\\":\\"login\\"}"}}}
        """,
        #"{"type":"result","is_error":false,"result":"Hi","usage":{"inputTokens":5,"outputTokens":6}}"#,
      ])
    #expect(
      events == [
        .started(sessionID: "c1"),
        .message("Hi"),
        .toolUse(name: "read", summary: "README.md"),
        .toolUse(name: "search", summary: "login"),
        .usage(TokenUsage(input: 5, output: 6)),
        .finished(AgentResult(isSuccess: true, text: "Hi")),
      ])
  }

  @Test func parsesAntigravityAndJoinsFragments() {
    let events = parse(
      .antigravity,
      [
        #"{"event":"init","conversation_id":"a1","init":{}}"#,
        #"{"event":"step_update","step_update":{"step_index":0,"state":"ACTIVE","text_delta":"Hel"}}"#,
        #"{"event":"step_update","step_update":{"step_index":0,"state":"DONE","text_delta":"lo"}}"#,
        """
        {"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE",\
        "tool_name":"run_command","tool_info":{"parameters":{"CommandLine":"ls"}}}}
        """,
        """
        {"event":"step_update","step_update":{"step_index":1,"state":"ERROR",\
        "tool_name":"run_command","tool_info":{"error":{"message":"denied"}}}}
        """,
        """
        {"event":"result","result":{"status":"SUCCESS","response":"Hello",\
        "usage":{"input_tokens":7,"output_tokens":8}}}
        """,
      ])
    #expect(
      events == [
        .started(sessionID: "a1"),
        .message("Hello"),
        .toolUse(name: "run_command", summary: "ls"),
        .diagnostic("Tool failed: denied"),
        .usage(TokenUsage(input: 7, output: 8)),
        .finished(AgentResult(isSuccess: true, text: "Hello")),
      ])
  }

  @Test func reportsAntigravityFailure() {
    let lines = [
      #"{"event":"result","result":{"status":"ERROR","error":"quota"}}"#,
      #"{"event":"result","result":{"status":"CANCELED"}}"#,
    ]
    #expect(
      parse(.antigravity, lines) == [
        .finished(AgentResult(isSuccess: false, text: "quota")),
        .finished(AgentResult(isSuccess: false, text: "Status: CANCELED")),
      ])
  }

  @Test func announcesAntigravityToolsWithoutStepIndex() {
    let lines = [
      #"{"event":"step_update","step_update":{"state":"ACTIVE","tool_name":"read"}}"#,
      #"{"event":"step_update","step_update":{"state":"ACTIVE","tool_name":"write"}}"#,
    ]
    #expect(
      parse(.antigravity, lines) == [
        .toolUse(name: "read", summary: ""),
        .toolUse(name: "write", summary: ""),
      ])
  }

  @Test func parsesCodex() {
    let events = parse(
      .codex,
      [
        #"{"type":"thread.started","thread_id":"t1"}"#,
        #"{"type":"turn.started"}"#,
        #"{"type":"item.completed","item":{"id":"r0","type":"reasoning","text":"thinking"}}"#,
        """
        {"type":"item.started","item":{"id":"c1","type":"command_execution",\
        "command":"swift test","status":"in_progress"}}
        """,
        """
        {"type":"item.updated","item":{"id":"c1","type":"command_execution",\
        "command":"swift test","aggregated_output":"ok","status":"in_progress"}}
        """,
        """
        {"type":"item.completed","item":{"id":"c1","type":"command_execution",\
        "command":"swift test","aggregated_output":"ok","exit_code":0,"status":"completed"}}
        """,
        """
        {"type":"item.completed","item":{"id":"c2","type":"command_execution",\
        "command":"make check","aggregated_output":"boom\\u001B[31m\\u202E",\
        "exit_code":1,"status":"failed"}}
        """,
        """
        {"type":"item.completed","item":{"id":"f1","type":"file_change",\
        "changes":[{"path":"Sources/A.swift","kind":"update"},\
        {"path":"Sources/B.swift","kind":"add"}],"status":"completed"}}
        """,
        """
        {"type":"item.completed","item":{"id":"f2","type":"file_change",\
        "changes":[{"path":"Sources/C.swift","kind":"delete"}],"status":"failed"}}
        """,
        """
        {"type":"item.started","item":{"id":"m1","type":"mcp_tool_call",\
        "server":"github","tool":"create_issue","status":"in_progress"}}
        """,
        """
        {"type":"item.completed","item":{"id":"m1","type":"mcp_tool_call",\
        "server":"github","tool":"create_issue","status":"completed"}}
        """,
        """
        {"type":"item.completed","item":{"id":"m2","type":"mcp_tool_call",\
        "server":"jira","tool":"update","status":"failed",\
        "error":{"message":"forbidden\\u202E"}}}
        """,
        #"{"type":"item.completed","item":{"id":"e1","type":"error","message":"retrying"}}"#,
        #"{"type":"item.completed","item":{"id":"a1","type":"agent_message","text":"Done\u202E!"}}"#,
        #"{"type":"error","message":"Reconnecting\u0007..."}"#,
        """
        {"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":80,\
        "output_tokens":20}}
        """,
      ])
    #expect(
      events == [
        .started(sessionID: "t1"),
        .toolUse(name: "Command", summary: "swift test"),
        .toolUse(name: "Command", summary: "make check"),
        .diagnostic("Command exited 1: boom[31m"),
        .toolUse(name: "File change", summary: "update Sources/A.swift, add Sources/B.swift"),
        .toolUse(name: "File change", summary: "delete Sources/C.swift"),
        .diagnostic("File change failed: delete Sources/C.swift"),
        .toolUse(name: "MCP", summary: "github/create_issue"),
        .toolUse(name: "MCP", summary: "jira/update"),
        .diagnostic("Tool failed: forbidden"),
        .diagnostic("retrying"),
        .message("Done!"),
        .diagnostic("Reconnecting..."),
        .usage(TokenUsage(input: 100, output: 20)),
        .finished(AgentResult(isSuccess: true, text: "Done!")),
      ])
  }

  @Test func reportsCodexTurnFailure() {
    let lines = [
      #"{"type":"turn.failed","error":{"message":"quota exceeded\u202E"}}"#,
      #"{"type":"turn.failed","error":"not-an-object"}"#,
    ]
    #expect(
      parse(.codex, lines) == [
        .finished(AgentResult(isSuccess: false, text: "quota exceeded")),
        .finished(AgentResult(isSuccess: false, text: "")),
      ])
  }

  @Test func codexSurvivesMalformedShapesAndResetsAcrossTurns() {
    let lines = [
      #"{"type":"item.completed"}"#,
      #"{"type":"item.completed","item":null}"#,
      #"{"type":"item.completed","item":[]}"#,
      #"{"type":"item.completed","item":{"type":123}}"#,
      #"{"type":"item.completed","item":{"type":"future_item","value":1}}"#,
      #"{"type":"item.completed","item":{"type":"file_change","changes":"bad"}}"#,
      #"{"type":"item.completed","item":{"type":"error","message":42}}"#,
      #"{"type":"item.completed","item":{"type":"agent_message","text":"   "}}"#,
      #"{"type":"error","message":42}"#,
      #"{"type":"item.started","item":{"type":"command_execution","command":"ls"}}"#,
      #"{"type":"item.completed","item":{"type":"command_execution","command":"ls","exit_code":0}}"#,
      """
      {"type":"item.completed","item":{"id":"c3","type":"command_execution",\
      "command":"echo","status":"failed","exit_code":0}}
      """,
      #"{"type":"item.completed","item":{"id":"m3","type":"mcp_tool_call","tool":"search","status":"failed"}}"#,
      #"{"type":"item.completed","item":{"type":"agent_message","text":"First"}}"#,
      #"{"type":"turn.completed","usage":{"input_tokens":"bad","output_tokens":null}}"#,
      #"{"type":"turn.started"}"#,
      #"{"type":"turn.completed","usage":{"output_tokens":9}}"#,
    ]
    #expect(
      parse(.codex, lines) == [
        .toolUse(name: "Command", summary: "ls"),
        .toolUse(name: "Command", summary: "echo"),
        .diagnostic("Command failed"),
        .toolUse(name: "MCP", summary: "search"),
        .diagnostic("Tool failed: search"),
        .message("First"),
        .finished(AgentResult(isSuccess: true, text: "First")),
        .usage(TokenUsage(input: 0, output: 9)),
        .finished(AgentResult(isSuccess: true, text: "")),
      ])
  }

  @Test(arguments: RunnerTemplate.Format.allCases)
  func survivesMalformedLines(format: RunnerTemplate.Format) {
    #expect(parse(format, ["", "   "]) == [])
    for line in ["not json", #"{"type":"assist"#, "[1,2]", "42"] {
      guard case .diagnostic = parse(format, [line]).first else {
        Issue.record("No diagnostic for \(line)")
        continue
      }
    }
    let odd = [
      "{}", #"{"type":7}"#, #"{"type":"future"}"#, #"{"event":"future"}"#,
      #"{"type":"assistant","message":null}"#, #"{"type":"assistant","message":{"content":[1]}}"#,
      #"{"type":"tool_call","subtype":"started","tool_call":[]}"#, #"{"event":"step_update"}"#,
      #"{"type":"control_request","request":{}}"#,
    ]
    #expect(parse(format, odd) == [])
  }

  @Test(arguments: RunnerTemplate.Format.allCases)
  func continuesAfterAMalformedLine(format: RunnerTemplate.Format) {
    let start =
      switch format {
      case .antigravity: #"{"event":"init","conversation_id":"x"}"#
      case .codex: #"{"type":"thread.started","thread_id":"x"}"#
      case .claudeCode, .cursor: #"{"type":"system","subtype":"init","session_id":"x"}"#
      }
    #expect(parse(format, ["{broken", start]).last == .started(sessionID: "x"))
  }
}
