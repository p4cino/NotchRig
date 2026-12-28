import DevHubCore

/// Codex CLI: `codex exec --json -- <prompt>`.
///
/// Codex reports item lifecycles across separate lines, so this decoder remembers which items were
/// already announced and keeps the turn's last agent message for `turn.completed`.
struct CodexEventDecoder: AgentEventDecoder {
  private var announcedItems: Set<String> = []
  private var lastMessage = ""

  mutating func events(from json: JSONValue) -> [AgentEvent] {
    switch json["type"]?.stringValue {
    case "thread.started":
      announcedItems = []
      lastMessage = ""
      let threadID = (json["thread_id"]?.stringValue ?? "").sanitizedForDisplay
      return [.started(sessionID: threadID)]
    case "turn.started":
      announcedItems = []
      lastMessage = ""
      return []
    case "item.started", "item.updated", "item.completed":
      guard let lifecycle = json["type"]?.stringValue, let item = json["item"],
        item.objectValue != nil
      else { return [] }
      return events(for: item, lifecycle: lifecycle)
    case "turn.completed":
      let result = AgentResult(isSuccess: true, text: lastMessage)
      announcedItems = []
      lastMessage = ""
      return usage(from: json["usage"]) + [.finished(result)]
    case "turn.failed":
      announcedItems = []
      lastMessage = ""
      let message =
        (json["error"]?["message"]?.stringValue ?? json["message"]?.stringValue ?? "").logExcerpt
      return [.finished(AgentResult(isSuccess: false, text: message))]
    case "error":
      let message =
        (json["message"]?.stringValue ?? json["error"]?["message"]?.stringValue ?? "").logExcerpt
      return message.isEmpty ? [] : [.diagnostic(message)]
    default:
      return []
    }
  }

  private mutating func events(for item: JSONValue, lifecycle: String) -> [AgentEvent] {
    switch item["type"]?.stringValue {
    case "agent_message":
      return agentMessage(from: item, lifecycle: lifecycle)
    case "command_execution":
      return commandExecution(from: item, lifecycle: lifecycle)
    case "file_change":
      return fileChange(from: item, lifecycle: lifecycle)
    case "mcp_tool_call":
      return mcpToolCall(from: item, lifecycle: lifecycle)
    case "reasoning":
      // Match ClaudeEventDecoder's handling of `thinking`: keep internal reasoning out of
      // assistant messages, diagnostics, and the final result text.
      return []
    case "error":
      return itemError(from: item, lifecycle: lifecycle)
    default:
      return []
    }
  }

  private mutating func agentMessage(from item: JSONValue, lifecycle: String) -> [AgentEvent] {
    guard lifecycle == "item.completed",
      let text = item["text"]?.stringValue?.sanitizedForDisplay,
      text.contains(where: { !$0.isWhitespace })
    else { return [] }
    lastMessage = text
    return [.message(text)]
  }

  private mutating func commandExecution(from item: JSONValue, lifecycle: String) -> [AgentEvent] {
    var events: [AgentEvent] = []
    if shouldAnnounce(item, lifecycle: lifecycle) {
      let command = (item["command"]?.stringValue ?? "").logExcerpt
      events.append(.toolUse(name: "Command", summary: command))
    }
    guard lifecycle == "item.completed" else { return events }
    let exitCode = item["exit_code"]?.intValue
    let isFailure = item["status"]?.stringValue == "failed" || (exitCode.map { $0 != 0 } ?? false)
    guard isFailure else { return events }
    let output = (item["aggregated_output"]?.stringValue ?? "").logExcerpt
    let prefix =
      if let exitCode, exitCode != 0 {
        "Command exited \(exitCode)"
      } else {
        "Command failed"
      }
    events.append(.diagnostic(output.isEmpty ? prefix : "\(prefix): \(output)"))
    return events
  }

  private func fileChange(from item: JSONValue, lifecycle: String) -> [AgentEvent] {
    guard lifecycle == "item.completed" else { return [] }
    let summary = fileChangeSummary(from: item["changes"]?.arrayValue ?? [])
    let isFailure = item["status"]?.stringValue == "failed"
    guard !summary.isEmpty || isFailure else { return [] }
    var events: [AgentEvent] = [.toolUse(name: "File change", summary: summary)]
    if isFailure {
      events.append(
        .diagnostic(summary.isEmpty ? "File change failed" : "File change failed: \(summary)"))
    }
    return events
  }

  private mutating func mcpToolCall(from item: JSONValue, lifecycle: String) -> [AgentEvent] {
    let server = (item["server"]?.stringValue ?? "").logExcerpt
    let tool = (item["tool"]?.stringValue ?? "").logExcerpt
    let summary = [server, tool].filter { !$0.isEmpty }.joined(separator: "/").logExcerpt
    var events: [AgentEvent] = []
    if shouldAnnounce(item, lifecycle: lifecycle) {
      events.append(.toolUse(name: "MCP", summary: summary))
    }
    guard lifecycle == "item.completed", item["status"]?.stringValue == "failed" else {
      return events
    }
    let error = (item["error"]?["message"]?.stringValue ?? "").logExcerpt
    let fallback = summary.isEmpty ? "MCP" : summary
    events.append(.diagnostic("Tool failed: \(error.isEmpty ? fallback : error)"))
    return events
  }

  private func itemError(from item: JSONValue, lifecycle: String) -> [AgentEvent] {
    guard lifecycle == "item.completed",
      let message = item["message"]?.stringValue?.logExcerpt,
      !message.isEmpty
    else { return [] }
    return [.diagnostic(message)]
  }

  private mutating func shouldAnnounce(_ item: JSONValue, lifecycle: String) -> Bool {
    if let id = item["id"]?.stringValue, !id.isEmpty {
      return announcedItems.insert(id).inserted
    }
    return lifecycle == "item.started"
  }

  private func fileChangeSummary(from changes: [JSONValue]) -> String {
    let parts = changes.compactMap { change -> String? in
      guard let path = change["path"]?.stringValue?.sanitizedForDisplay, !path.isEmpty else {
        return nil
      }
      if let kind = change["kind"]?.stringValue?.sanitizedForDisplay, !kind.isEmpty {
        return "\(kind) \(path)"
      }
      return path
    }
    return parts.joined(separator: ", ").logExcerpt
  }

  private func usage(from json: JSONValue?) -> [AgentEvent] {
    let input = json?["input_tokens"]?.intValue
    let output = json?["output_tokens"]?.intValue
    guard input != nil || output != nil else { return [] }
    // OpenAI reports `cached_input_tokens` as a subset of `input_tokens`, so adding it would
    // double-count cached tokens.
    return [.usage(TokenUsage(input: input ?? 0, output: output ?? 0))]
  }
}
