import Foundation

/// Cleaning and folding of the text a bookmark holds. Browsers and users can send anything.
enum BookmarkText {
  static let titleLimit = 300
  static let noteLimit = 2000
  static let tagLimit = 40
  static let tagsPerBookmark = 20
  static let folderNameLimit = 60

  /// Marks that reorder or hide text: they could make a title read differently from what it is.
  private static let bidirectionalControls: Set<Unicode.Scalar> = [
    "\u{061C}", "\u{200E}", "\u{200F}",
    "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
    "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
  ]

  /// Lowercase, without diacritics. "ł" is a letter of its own that folding keeps.
  static func fold(_ text: String) -> String {
    text
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .replacingOccurrences(of: "ł", with: "l")
  }

  /// One line: newlines, tabs and other controls become a space, runs of spaces collapse and
  /// direction marks are dropped.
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

  /// Free text: line breaks stay, other controls and direction marks go.
  static func note(_ text: String) -> String {
    var result = String.UnicodeScalarView()
    let unified = text.replacingOccurrences(of: "\r\n", with: "\n")
    for scalar in unified.unicodeScalars where !bidirectionalControls.contains(scalar) {
      if scalar == "\n" || scalar == "\t" || scalar.properties.generalCategory != .control {
        result.append(scalar)
      }
    }
    return String(String(result).trimmingCharacters(in: .whitespacesAndNewlines).prefix(noteLimit))
  }

  static func folderName(_ text: String) -> String {
    singleLine(text, limit: folderNameLimit)
  }

  /// `nil` for a tag that is empty once cleaned.
  static func tag(_ text: String) -> String? {
    var tag = singleLine(text, limit: 200)
    while tag.hasPrefix("#") {
      tag.removeFirst()
    }
    tag = String(tag.trimmingCharacters(in: .whitespaces).lowercased().prefix(tagLimit))
    return tag.isEmpty ? nil : tag
  }

  /// Cleaned, without duplicates (also by diacritics), in the order given, at most 20.
  static func tags(_ texts: [String]) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []
    for text in texts {
      guard let tag = tag(text), seen.insert(fold(tag)).inserted else { continue }
      result.append(tag)
      if result.count == tagsPerBookmark { break }
    }
    return result
  }

  /// Tags typed in one field, separated by commas or line breaks.
  static func parseTags(_ input: String) -> [String] {
    tags(input.split(whereSeparator: { $0 == "," || $0.isNewline }).map(String.init))
  }

  /// Words of `text` for matching: letters and digits only, folded.
  static func words(in text: String) -> [String] {
    fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }
}
