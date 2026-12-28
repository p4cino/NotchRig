import DevHubCore

/// Turns lines of `stream-json` output into events.
///
/// The CLIs change often, so the parser never fails: unknown events are skipped, and a line that
/// is not JSON becomes a diagnostic.
struct StreamJSONParser {
  private var decoder: any AgentEventDecoder

  init(format: RunnerTemplate.Format) {
    decoder =
      switch format {
      case .claudeCode: ClaudeEventDecoder()
      case .cursor: CursorEventDecoder()
      case .antigravity: AntigravityEventDecoder()
      case .codex: CodexEventDecoder()
      }
  }

  mutating func events(from line: String) -> [AgentEvent] {
    parse(line).events
  }

  mutating func parse(_ line: String) -> (json: JSONValue?, events: [AgentEvent]) {
    guard line.contains(where: { !$0.isWhitespace }) else { return (nil, []) }
    guard let json = JSONValue(parsing: line), json.objectValue != nil else {
      return (nil, [.diagnostic("Skipped unreadable output: \(line.logExcerpt)")])
    }
    return (json, decoder.events(from: json))
  }
}

/// Knows the event schema of one CLI.
protocol AgentEventDecoder {
  mutating func events(from json: JSONValue) -> [AgentEvent]
}

enum ToolSummary {
  /// Input fields that say best what a tool does, most telling first.
  private static let keys = [
    "command", "CommandLine", "file_path", "path", "TargetFile", "AbsolutePath", "notebook_path",
    "pattern", "globPattern", "query", "Query", "url", "Url", "skill", "description",
  ]

  static func make(from input: JSONValue?) -> String {
    keys.lazy.compactMap { input?[$0]?.stringValue }.first?.logExcerpt ?? ""
  }
}

extension String {
  /// One short line for the log.
  var logExcerpt: String {
    sanitizedForDisplay
      .split(whereSeparator: \.isNewline).joined(separator: " ")
      .truncated(to: 200)
  }
}

extension JSONValue {
  /// The text blocks of a chat message.
  var messageText: String {
    let content = self["message"]?["content"]
    if let text = content?.stringValue { return text }
    return (content?.arrayValue ?? [])
      .filter { $0["type"]?.stringValue == "text" }
      .compactMap { $0["text"]?.stringValue }
      .joined()
  }
}
