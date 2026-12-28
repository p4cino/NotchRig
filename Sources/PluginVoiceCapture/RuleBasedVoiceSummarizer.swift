import Foundation

/// A plain summary without a model: the first sentences, and the lines that look like a task.
///
/// It is the fallback the user can pick when the on-device model is unavailable. It is pure Swift,
/// does no I/O and never leaves the process. Quality is modest by design: it quotes, it does not
/// paraphrase.
struct RuleBasedVoiceSummarizer: VoiceSummarizer {
  /// Phrases that mark a sentence as something to do. Compared after `foldForMatching`, so no
  /// diacritics or capitals, and padded with spaces so they match whole words only.
  private static let cues = [
    "todo", "to do", "action item", "need to", "needs to", "have to", "has to",
    "remember to", "dont forget", "do not forget", "make sure", "i must", "we must", "i should",
    "we should", "musze", "musimy", "trzeba", "nalezy", "pamietaj", "nie zapomnij",
    "nie zapomnijmy", "do zrobienia", "upewnij sie", "zadanie",
  ]

  /// Leading words that only say "I have to"; they are cut so the item starts with the verb.
  private static let leadIns = [
    "i need to ", "we need to ", "need to ", "i have to ", "we have to ", "i must ", "we must ",
    "i should ", "we should ", "remember to ", "don't forget to ", "do not forget to ",
    "make sure to ", "muszę ", "musimy ", "trzeba ", "należy ", "nie zapomnij o ",
    "nie zapomnij ", "pamiętaj, żeby ", "pamiętaj żeby ", "pamiętaj aby ", "pamiętaj o ",
  ]

  func availability() -> VoiceSummarizerAvailability { .available }

  func summarize(_ transcript: String, language: VoiceLanguage) async throws -> VoiceSummaryResult {
    try summarizeSync(transcript)
  }

  func summarizeSync(_ transcript: String) throws(VoiceSummaryError) -> VoiceSummaryResult {
    let text = VoiceTranscriptText.normalized(transcript)
    guard !text.isEmpty else { throw .emptyTranscript }

    var items: [String] = []
    var sentences: [String] = []
    for line in text.components(separatedBy: "\n") {
      if let item = VoiceSummaryValidator.bulletContent(of: line) {
        items.append(item)
      } else {
        sentences += Self.sentences(in: line)
      }
    }
    // A text made only of list lines has no sentences: the lines themselves are the summary.
    let summarySource = sentences.isEmpty ? items : sentences
    let summary = summarySource.prefix(VoiceSummaryLimits.fallbackSentenceCount)
      .joined(separator: " ")

    for sentence in sentences where Self.isActionable(sentence) {
      items.append(Self.itemText(of: sentence))
    }
    return try VoiceSummaryValidator.validated(
      summary: summary, actionItems: items, source: .ruleBased)
  }

  /// Splits at `.`, `!`, `?` and `…` that end a word. `3.5` and `a.b` are left whole. A line break
  /// has already ended the previous sentence.
  static func sentences(in line: String) -> [String] {
    var result: [String] = []
    var current = ""
    let characters = Array(line)
    var index = 0
    while index < characters.count {
      let character = characters[index]
      current.append(character)
      if ".!?…".contains(character) {
        // Several marks or a closing quote belong to the sentence they end.
        while index + 1 < characters.count,
          ".!?…\"”’)»".contains(characters[index + 1])
        {
          index += 1
          current.append(characters[index])
        }
        if index + 1 >= characters.count || characters[index + 1].isWhitespace {
          let sentence = current.trimmingCharacters(in: .whitespaces)
          if !sentence.isEmpty { result.append(sentence) }
          current = ""
        }
      }
      index += 1
    }
    let rest = current.trimmingCharacters(in: .whitespaces)
    if !rest.isEmpty { result.append(rest) }
    return result
  }

  static func isActionable(_ sentence: String) -> Bool {
    // Questions are not instructions to anyone.
    guard !sentence.hasSuffix("?") else { return false }
    let padded = " " + words(in: sentence) + " "
    return cues.contains { padded.contains(" \($0) ") }
  }

  /// Lowercase words with no diacritics, apostrophes or punctuation, separated by single spaces.
  static func words(in text: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in VoiceTextSanitizer.foldForMatching(text).unicodeScalars {
      if scalar == "'" || scalar == "\u{2019}" { continue }
      if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
        scalars.append(scalar)
      } else {
        scalars.append(" ")
      }
    }
    return String(scalars).split(separator: " ").joined(separator: " ")
  }

  static func itemText(of sentence: String) -> String {
    let lowered = sentence.lowercased()
    for lead in leadIns where lowered.hasPrefix(lead) {
      let rest = String(sentence.dropFirst(lead.count))
      guard let first = rest.first else { break }
      return first.uppercased() + rest.dropFirst()
    }
    return sentence
  }
}
