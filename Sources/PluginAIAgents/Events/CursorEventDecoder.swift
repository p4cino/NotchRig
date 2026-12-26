import DevHubCore

/// Cursor CLI: `agent -p --output-format stream-json`.
struct CursorEventDecoder: AgentEventDecoder {
  private static let toolSuffix = "ToolCall"

  func events(from json: JSONValue) -> [AgentEvent] {
    switch json["type"]?.stringValue {
    case "system" where json["subtype"]?.stringValue == "init":
      return [.started(sessionID: json["session_id"]?.stringValue ?? "")]
    case "assistant":
      let text = json.messageText
      return text.isEmpty ? [] : [.message(text)]
    case "tool_call" where json["subtype"]?.stringValue == "started":
      return json["tool_call"].flatMap(toolUse).map { [$0] } ?? []
    case "result":
      let isSuccess = json["is_error"]?.boolValue != true
      let result = AgentResult(isSuccess: isSuccess, text: json["result"]?.stringValue ?? "")
      return usage(from: json["usage"]) + [.finished(result)]
    default:
      return []
    }
  }

  /// Built-in tools are keyed by kind, as in `{"readToolCall": {"args": …}}`. Others use
  /// `{"function": {"name": …, "arguments": "<JSON>"}}`.
  private func toolUse(_ call: JSONValue) -> AgentEvent? {
    if let function = call["function"] {
      let arguments = function["arguments"]?.stringValue.flatMap(JSONValue.init(parsing:))
      return .toolUse(
        name: function["name"]?.stringValue ?? "Tool", summary: ToolSummary.make(from: arguments))
    }
    let key = call.objectValue?.keys.sorted().first { $0.hasSuffix(Self.toolSuffix) }
    guard let key else { return nil }
    return .toolUse(
      name: String(key.dropLast(Self.toolSuffix.count)),
      summary: ToolSummary.make(from: call[key]?["args"]))
  }

  private func usage(from json: JSONValue?) -> [AgentEvent] {
    guard let input = json?["inputTokens"]?.intValue, let output = json?["outputTokens"]?.intValue
    else { return [] }
    return [.usage(TokenUsage(input: input, output: output))]
  }
}
