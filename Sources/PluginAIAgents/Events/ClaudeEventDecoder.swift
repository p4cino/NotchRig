import DevHubCore

/// Claude Code: `claude -p --output-format stream-json --verbose`.
struct ClaudeEventDecoder: AgentEventDecoder {
  func events(from json: JSONValue) -> [AgentEvent] {
    switch json["type"]?.stringValue {
    case "system" where json["subtype"]?.stringValue == "init":
      return [.started(sessionID: json["session_id"]?.stringValue ?? "")]
    case "assistant":
      return (json["message"]?["content"]?.arrayValue ?? []).compactMap(event(for:))
    case "user":
      return (json["message"]?["content"]?.arrayValue ?? []).compactMap(failure(of:))
    case "control_request":
      return approval(from: json).map { [.approvalRequested($0)] } ?? []
    case "control_cancel_request":
      return json["request_id"]?.stringValue.map { [.approvalWithdrawn(id: $0)] } ?? []
    case "result":
      return result(from: json)
    default:
      return []
    }
  }

  private func event(for block: JSONValue) -> AgentEvent? {
    switch block["type"]?.stringValue {
    case "text":
      guard let text = block["text"]?.stringValue, !text.isEmpty else { return nil }
      return .message(text)
    case "tool_use":
      return .toolUse(
        name: block["name"]?.stringValue ?? "Tool",
        summary: ToolSummary.make(from: block["input"]))
    default:
      return nil
    }
  }

  private func failure(of block: JSONValue) -> AgentEvent? {
    guard
      block["type"]?.stringValue == "tool_result", block["is_error"]?.boolValue == true
    else { return nil }
    let content = block["content"]
    let text =
      content?.stringValue
      ?? (content?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: " ")
    return .diagnostic("Tool failed: \(text.logExcerpt)")
  }

  private func approval(from json: JSONValue) -> ApprovalRequest? {
    guard
      let id = json["request_id"]?.stringValue,
      let request = json["request"], request["subtype"]?.stringValue == "can_use_tool"
    else { return nil }
    return ApprovalRequest(
      id: id,
      toolName: request["tool_name"]?.stringValue ?? "Tool",
      input: request["input"] ?? [:])
  }

  private func result(from json: JSONValue) -> [AgentEvent] {
    let subtype = json["subtype"]?.stringValue ?? ""
    let isSuccess = json["is_error"]?.boolValue != true && !subtype.hasPrefix("error")
    let errors = (json["errors"]?.arrayValue ?? []).compactMap(\.stringValue)
    let text = json["result"]?.stringValue ?? errors.joined(separator: " ")
    let usage = TokenUsage(
      input: ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
        .reduce(0) { TokenUsage.saturatingAdd($0, json["usage"]?[$1]?.intValue ?? 0) },
      output: json["usage"]?["output_tokens"]?.intValue ?? 0)
    return [
      .usage(usage),
      .finished(AgentResult(isSuccess: isSuccess, text: text.isEmpty ? subtype : text)),
    ]
  }
}

/// The lines Notch Hub writes to Claude Code's standard input.
enum ClaudeControlProtocol {
  static func userMessage(_ text: String) -> JSONValue {
    ["type": "user", "message": ["role": "user", "content": .string(text)]]
  }

  /// Claude Code requires the unchanged input in an approval, and a reason in a refusal.
  static func answer(
    to request: ApprovalRequest, _ decision: ApprovalDecision, reason: String
  ) -> JSONValue {
    let response: JSONValue =
      switch decision {
      case .approve: ["behavior": "allow", "updatedInput": request.input]
      case .deny: ["behavior": "deny", "message": .string(reason)]
      }
    return [
      "type": "control_response",
      "response": [
        "subtype": "success", "request_id": .string(request.id), "response": response,
      ],
    ]
  }

  /// Refuses a request this version does not support, so that Claude Code does not wait forever.
  /// Returns `nil` if `json` is not such a request.
  static func refusal(ofUnsupported json: JSONValue) -> JSONValue? {
    guard
      json["type"]?.stringValue == "control_request",
      let id = json["request_id"], json["request"]?["subtype"]?.stringValue != "can_use_tool"
    else { return nil }
    return [
      "type": "control_response",
      "response": [
        "subtype": "error", "request_id": id, "error": "Notch Hub does not support this request.",
      ],
    ]
  }
}
