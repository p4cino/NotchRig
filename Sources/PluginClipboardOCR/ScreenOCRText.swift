import Foundation

/// Text recognised in a screen region, after post-processing.
struct ScreenOCRText: Equatable, Sendable {
  /// One recognised line per row.
  let text: String
  let lineCount: Int

  /// The text with soft line breaks joined, for pasting into a paragraph.
  var joinedText: String {
    ScreenOCRTextProcessor.joinLines(text)
  }

  var characterCount: Int { text.count }
}

/// Pure post-processing of recognised lines. Vision and AppKit stay out of it.
enum ScreenOCRTextProcessor {
  /// Longest text kept, in characters. A full-screen capture of dense text stays far below it.
  static let maximumCharacters = 200_000

  /// Trims each line, drops empty ones and control characters, and bounds the total length.
  /// Returns `nil` when nothing readable is left.
  static func process(lines rawLines: [String]) -> ScreenOCRText? {
    var lines: [String] = []
    var total = 0
    for raw in rawLines {
      for piece in raw.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
        let line = sanitized(String(piece)).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { continue }
        if total + line.count > maximumCharacters {
          let room = maximumCharacters - total
          if room > 0 { lines.append(String(line.prefix(room))) }
          return result(lines)
        }
        lines.append(line)
        total += line.count + 1
      }
    }
    return result(lines)
  }

  /// Joins the lines of a paragraph with single spaces and mends words that were hyphenated at a
  /// line break (`inter-` + `national` becomes `international`). A hyphen is kept when the next line
  /// does not start with a lowercase letter, so `well-` + `Known` and list dashes survive.
  static func joinLines(_ text: String) -> String {
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
    var output = ""
    for line in lines {
      guard !output.isEmpty else {
        output = line
        continue
      }
      if endsWithSoftHyphen(output), line.first?.isLowercase == true {
        output.removeLast()
        output += line
      } else {
        output += " " + line
      }
    }
    return output
  }

  private static func endsWithSoftHyphen(_ text: String) -> Bool {
    guard text.last == "-" else { return false }
    let beforeHyphen = text.dropLast().last
    return beforeHyphen?.isLetter == true
  }

  private static func sanitized(_ line: String) -> String {
    String(
      String.UnicodeScalarView(
        line.unicodeScalars.filter { scalar in
          scalar == "\t" || !(scalar.properties.generalCategory == .control)
        }))
  }

  private static func result(_ lines: [String]) -> ScreenOCRText? {
    lines.isEmpty ? nil : ScreenOCRText(text: lines.joined(separator: "\n"), lineCount: lines.count)
  }
}
