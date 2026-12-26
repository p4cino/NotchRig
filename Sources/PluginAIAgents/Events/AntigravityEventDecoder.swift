import DevHubCore

/// Antigravity CLI: `agy --output-format stream-json -p=…`.
///
/// Steps are reported several times while they run, and text arrives in fragments, so this
/// decoder keeps state between lines.
struct AntigravityEventDecoder: AgentEventDecoder {
  private var partialText: [Int: String] = [:]
  private var announcedTools: Set<Int> = []

  mutating func events(from json: JSONValue) -> [AgentEvent] {
    switch json["event"]?.stringValue {
    case "init":
      return [.started(sessionID: json["conversation_id"]?.stringValue ?? "")]
    case "step_update":
      return json["step_update"].map { step($0) } ?? []
    case "result":
      return json["result"].map { result($0) } ?? []
    default:
      return []
    }
  }

  private mutating func step(_ step: JSONValue) -> [AgentEvent] {
    let stepIndex = step["step_index"]?.intValue
    let index = stepIndex ?? -1
    let isRunning = step["state"]?.stringValue == "ACTIVE"
    var events: [AgentEvent] = []

    if let tool = step["tool_name"]?.stringValue ?? step["tool_info"]?["name"]?.stringValue {
      let shouldAnnounce = stepIndex.map { announcedTools.insert($0).inserted } ?? true
      if shouldAnnounce {
        let input = step["tool_info"]?["parameters"]
        events.append(.toolUse(name: tool, summary: ToolSummary.make(from: input)))
      }
      if let message = step["tool_info"]?["error"]?["message"]?.stringValue {
        events.append(.diagnostic("Tool failed: \(message.logExcerpt)"))
      }
    }
    if let delta = step["text_delta"]?.stringValue {
      partialText[index, default: ""] += delta
    }
    if !isRunning, let text = partialText.removeValue(forKey: index) {
      events += message(text)
    }
    return events
  }

  private mutating func result(_ result: JSONValue) -> [AgentEvent] {
    var events = partialText.sorted { $0.key < $1.key }.flatMap { message($0.value) }
    partialText = [:]
    announcedTools = []
    if let usage = result["usage"] {
      events.append(
        .usage(
          TokenUsage(
            input: usage["input_tokens"]?.intValue ?? 0,
            output: usage["output_tokens"]?.intValue ?? 0)))
    }
    let status = result["status"]?.stringValue ?? "unknown"
    let isSuccess = status == "SUCCESS"
    let text = result[isSuccess ? "response" : "error"]?.stringValue ?? ""
    events.append(
      .finished(
        AgentResult(
          isSuccess: isSuccess, text: text.isEmpty && !isSuccess ? "Status: \(status)" : text)))
    return events
  }

  private func message(_ text: String) -> [AgentEvent] {
    text.contains { !$0.isWhitespace } ? [.message(text)] : []
  }
}
