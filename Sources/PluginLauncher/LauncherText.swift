import Foundation

/// Text normalization, sanitization, and length bounds for Launcher items and snippets.
enum LauncherText {
  static let titleLimit = 120
  static let keywordLimit = 60
  static let bodyLimit = 8_000
  static let queryLimit = 200

  /// Bidirectional control characters that could spoof displayed text direction.
  private static let bidirectionalControls: Set<Unicode.Scalar> = [
    "\u{061C}", "\u{200E}", "\u{200F}",
    "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
    "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
  ]

  /// Lowercase, diacritic-insensitive, and Polish `ł`/`Ł`-folded comparison form.
  static func fold(_ text: String) -> String {
    text
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .replacingOccurrences(of: "Ł", with: "l")
      .replacingOccurrences(of: "ł", with: "l")
  }

  /// Collapses whitespace and control characters into single spaces and drops bidi marks.
  static func singleLine(_ text: String, limit: Int) -> String {
    var result = String.UnicodeScalarView()
    var needsSpace = false
    for scalar in text.unicodeScalars where !bidirectionalControls.contains(scalar) {
      if scalar.properties.isWhitespace || scalar.properties.generalCategory == .control {
        needsSpace = !result.isEmpty
        continue
      }
      if needsSpace {
        result.append(" ")
        needsSpace = false
      }
      result.append(scalar)
    }
    return String(String(result).prefix(limit)).trimmingCharacters(in: .whitespaces)
  }

  static func title(_ text: String) -> String {
    singleLine(text, limit: titleLimit)
  }

  static func keyword(_ text: String) -> String {
    singleLine(text, limit: keywordLimit)
  }

  static func query(_ text: String) -> String {
    singleLine(text, limit: queryLimit)
  }

  /// Multi-line snippet body: preserves newlines and tabs, removes other controls and bidi marks.
  static func body(_ text: String) -> String {
    var result = String.UnicodeScalarView()
    let normalizedNewlines =
      text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    for scalar in normalizedNewlines.unicodeScalars where !bidirectionalControls.contains(scalar) {
      if scalar == "\n" || scalar == "\t" || scalar.properties.generalCategory != .control {
        result.append(scalar)
      }
    }
    return String(String(result).prefix(bodyLimit))
  }

  /// Whitespace-separated folded terms preserving punctuation such as `.`, `;`, or `!`.
  static func queryTerms(_ text: String) -> [String] {
    fold(singleLine(text, limit: queryLimit))
      .split(whereSeparator: { $0.isWhitespace })
      .map(String.init)
  }

  /// Word tokens starting at alphanumeric boundaries for word-prefix matching.
  static func wordTokens(in text: String) -> [String] {
    fold(text)
      .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
      .map(String.init)
  }
}
