import Foundation

/// Where a summary came from. Shown next to it, so the user knows what produced the text.
enum VoiceSummarySource: String, Hashable, Sendable {
  case foundationModels
  case ruleBased
}

/// Size limits for summaries and their action items. Everything a model or a rule produces is cut
/// to these before it reaches the screen or the Tasks & Planner.
enum VoiceSummaryLimits {
  /// What a recording keeps. A long transcript also would not fit the on-device model's context.
  static let maxTranscriptCharacters = 6000
  static let maxSummaryCharacters = 700
  static let maxActionItems = 10
  static let maxActionItemCharacters = 200
  static let fallbackSentenceCount = 3
}

/// A short summary and the action items found in one transcript. Always validated.
struct VoiceSummaryResult: Hashable, Sendable {
  let summary: String
  let actionItems: [String]
  let source: VoiceSummarySource
}

/// Why the on-device model cannot summarize right now. Nothing is ever sent to a service instead.
enum VoiceSummaryUnavailableReason: Hashable, Sendable {
  /// The user turned Foundation Models off for Voice Capture in Settings.
  case disabledInSettings
  case deviceNotEligible
  case appleIntelligenceDisabled
  case modelNotReady
  /// This build or this system has no Foundation Models framework.
  case frameworkMissing
  case unknown

  var message: String {
    switch self {
    case .disabledInSettings:
      L10n.string("Summaries by the on-device model are turned off in Voice Capture settings.")
    case .deviceNotEligible:
      L10n.string("This Mac does not support the on-device Apple Intelligence model.")
    case .appleIntelligenceDisabled:
      L10n.string(
        "Apple Intelligence is turned off. Turn it on in System Settings to summarize with the model."
      )
    case .modelNotReady:
      L10n.string("The on-device model is still downloading or getting ready. Try again later.")
    case .frameworkMissing:
      L10n.string("The on-device Foundation Models framework is not available on this system.")
    case .unknown:
      L10n.string("The on-device model is not available right now.")
    }
  }
}

enum VoiceSummarizerAvailability: Hashable, Sendable {
  case available
  case unavailable(VoiceSummaryUnavailableReason)
}

/// Failures of a summary. Never embeds the transcript.
enum VoiceSummaryError: Error, Hashable, Sendable {
  case unavailable(VoiceSummaryUnavailableReason)
  case emptyTranscript
  case emptyResult
  case contextTooLong
  case refused
  case unsupportedLanguage
  case failed

  var userMessage: String {
    switch self {
    case .unavailable(let reason): reason.message
    case .emptyTranscript: L10n.string("There is no text to summarize.")
    case .emptyResult: L10n.string("The model returned no usable summary.")
    case .contextTooLong: L10n.string("The text is too long for the on-device model.")
    case .refused: L10n.string("The on-device model declined to summarize this text.")
    case .unsupportedLanguage:
      L10n.string("The on-device model does not support the language of this text.")
    case .failed: L10n.string("The summary failed. Nothing was sent anywhere.")
    }
  }
}

/// Summarizes a transcript. The real implementation uses the on-device Foundation Models and
/// nothing else, never a network service. Tests replace it with a fake.
protocol VoiceSummarizer: Sendable {
  /// A pure check. It prompts for nothing and starts no model session.
  func availability() -> VoiceSummarizerAvailability

  func summarize(_ transcript: String, language: VoiceLanguage) async throws -> VoiceSummaryResult
}

/// Stands in where no model exists, such as the other platforms and standalone tests.
struct UnavailableVoiceSummarizer: VoiceSummarizer {
  func availability() -> VoiceSummarizerAvailability { .unavailable(.frameworkMissing) }

  func summarize(_ transcript: String, language: VoiceLanguage) async throws -> VoiceSummaryResult {
    throw VoiceSummaryError.unavailable(.frameworkMissing)
  }
}

/// Cleans and bounds everything a summarizer returns, so no output is trusted as it is.
enum VoiceSummaryValidator {
  /// Characters that start a list item in a typed or generated text.
  private static let bullets: Set<Character> = ["-", "*", "•", "–", "—", "·", "▪", "◦", "‣", "●"]

  /// Words a model or a person puts in front of an item. Matched case-insensitively.
  private static let labels = [
    "todo:", "to do:", "to-do:", "action item:", "action:", "task:", "zadanie:", "do zrobienia:",
  ]

  /// Validates a model's or a rule's output.
  static func validated(
    summary: String, actionItems: [String], source: VoiceSummarySource
  ) throws(VoiceSummaryError) -> VoiceSummaryResult {
    let cleanSummary = cleanSummary(summary)
    guard !cleanSummary.isEmpty else { throw .emptyResult }
    return VoiceSummaryResult(
      summary: cleanSummary, actionItems: cleanActionItems(actionItems), source: source)
  }

  /// One line of text, cut at a word boundary to `maxSummaryCharacters`.
  static func cleanSummary(_ raw: String) -> String {
    // `cleanField` may overshoot its limit by one character, so the cut is made here.
    truncated(
      VoiceTextSanitizer.cleanField(raw, maxLength: VoiceSummaryLimits.maxSummaryCharacters + 8),
      to: VoiceSummaryLimits.maxSummaryCharacters)
  }

  /// Cleans each item, drops empty and repeated ones, and keeps the first few.
  static func cleanActionItems(_ raw: [String]) -> [String] {
    var seen = Set<String>()
    var items: [String] = []
    for text in raw {
      guard let item = cleanActionItem(text) else { continue }
      guard seen.insert(VoiceTextSanitizer.foldForMatching(item)).inserted else { continue }
      items.append(item)
      if items.count == VoiceSummaryLimits.maxActionItems { break }
    }
    return items
  }

  /// Takes off list markers, check boxes, numbering and labels; collapses white space; cuts at a
  /// word boundary. `nil` when nothing is left.
  static func cleanActionItem(_ raw: String) -> String? {
    var text = VoiceTextSanitizer.cleanField(raw, maxLength: 4 * VoiceIntent.maxTitleLength)
    // Stripping one marker can expose another (`- [ ] 1. todo: call`), so go on until stable.
    for _ in 0..<4 {
      let stripped = stripMarker(text)
      if stripped == text { break }
      text = stripped
    }
    while let last = text.last, ".,;:!?".contains(last) { text.removeLast() }
    text = text.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    return truncated(text, to: VoiceSummaryLimits.maxActionItemCharacters)
  }

  /// The text of a list line (`- call Anna`, `2) send the file`, `[ ] pay`), or `nil` when the
  /// line is not one.
  static func bulletContent(of line: String) -> String? {
    let text = line.trimmingCharacters(in: .whitespaces)
    guard let first = text.first else { return nil }
    if bullets.contains(first) {
      let rest = text.dropFirst()
      guard rest.first?.isWhitespace == true else { return nil }
      return cleanActionItem(String(rest))
    }
    if first == "[", text.hasPrefix("[ ]") || text.lowercased().hasPrefix("[x]") {
      return cleanActionItem(String(text.dropFirst(3)))
    }
    let digits = text.prefix { $0.isASCII && $0.isNumber }
    if !digits.isEmpty, digits.count <= 2 {
      let afterDigits = text.dropFirst(digits.count)
      if let mark = afterDigits.first, mark == "." || mark == ")",
        afterDigits.dropFirst().first?.isWhitespace == true
      {
        return cleanActionItem(String(afterDigits.dropFirst()))
      }
    }
    return nil
  }

  static func truncated(_ text: String, to limit: Int) -> String {
    guard text.count > limit else { return text }
    let head = String(text.prefix(limit - 1))
    if let space = head.lastIndex(of: " "),
      head.distance(from: head.startIndex, to: space) > limit / 2
    {
      return String(head[..<space]) + "…"
    }
    return head + "…"
  }

  private static func stripMarker(_ text: String) -> String {
    var result = text.trimmingCharacters(in: .whitespaces)
    if let first = result.first, bullets.contains(first) {
      let rest = result.dropFirst()
      if rest.isEmpty || rest.first?.isWhitespace == true {
        result = rest.trimmingCharacters(in: .whitespaces)
      }
    }
    if result.hasPrefix("[ ]") || result.lowercased().hasPrefix("[x]") {
      result = String(result.dropFirst(3)).trimmingCharacters(in: .whitespaces)
    }
    let digits = result.prefix { $0.isASCII && $0.isNumber }
    if !digits.isEmpty, digits.count <= 2 {
      let afterDigits = result.dropFirst(digits.count)
      if let mark = afterDigits.first, mark == "." || mark == ")",
        afterDigits.dropFirst().first?.isWhitespace == true
      {
        result = afterDigits.dropFirst().trimmingCharacters(in: .whitespaces)
      }
    }
    let lowered = result.lowercased()
    for label in labels where lowered.hasPrefix(label) {
      result = String(result.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
      break
    }
    return result
  }
}

/// Text of a transcript as the summary and the agent hand-off use it.
enum VoiceTranscriptText {
  /// One cleaned line per non-empty line, joined by `\n`, at most `maxCharacters` characters.
  /// Control and bidi characters are gone, runs of white space inside a line become one space.
  static func normalized(
    _ text: String, maxCharacters: Int = VoiceSummaryLimits.maxTranscriptCharacters
  ) -> String {
    var lines: [String] = []
    var remaining = maxCharacters
    for line in text.components(separatedBy: .newlines) where remaining > 0 {
      let clean = VoiceTextSanitizer.cleanField(line, maxLength: remaining)
      guard !clean.isEmpty else { continue }
      lines.append(clean)
      // The newline that joins this line to the next one counts too.
      remaining -= clean.count + 1
    }
    // `cleanField` may overshoot its limit by one character per line.
    return String(lines.joined(separator: "\n").prefix(maxCharacters))
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
