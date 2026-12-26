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
      format == .antigravity
      ? #"{"event":"init","conversation_id":"x"}"#
      : #"{"type":"system","subtype":"init","session_id":"x"}"#
    #expect(parse(format, ["{broken", start]).last == .started(sessionID: "x"))
  }
}
