import DevHubCore

/// Reads the output of a user-defined agent: every line of text is progress, and the last lines
/// are the answer. A program that speaks no JSON dialect needs nothing else.
struct GenericLineDecoder {
  static let maximumLineLength = 4000
  static let answerLines = 20
  static let maximumAnswerLength = 2000

  private var recent: [String] = []

  mutating func events(from line: String) -> [AgentEvent] {
    let text = line.sanitizedForDisplay
    guard text.contains(where: { !$0.isWhitespace }) else { return [] }
    let shown = text.truncated(to: Self.maximumLineLength)
    recent = recent.suffix(Self.answerLines - 1) + [shown]
    return [.message(shown)]
  }

  /// The result of a program that exited with status 0.
  var result: AgentResult {
    AgentResult(
      isSuccess: true,
      text: recent.joined(separator: "\n").truncated(to: Self.maximumAnswerLength))
  }
}
