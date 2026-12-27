import Foundation

/// Validation failures for Apple Shortcut names passed to `/usr/bin/shortcuts`.
public enum ShortcutNameError: Error, Equatable, Sendable {
  case empty
  case tooLong
  case invalidCharacters
}

/// Strictly validated shortcut name safe to pass as a single argv entry after `--`.
public struct ValidatedShortcutName: Hashable, Codable, Sendable {
  public static let maxLength = 256

  public let value: String

  public static func validate(_ raw: String) throws(ShortcutNameError) -> ValidatedShortcutName {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw .empty }
    // Preserve interior spaces verbatim, but reject leading/trailing line breaks or controls
    // by checking the original string for forbidden scalars.
    guard raw.count <= maxLength else { throw .tooLong }
    guard !raw.hasPrefix("-") else { throw .invalidCharacters }
    for scalar in raw.unicodeScalars {
      if scalar.value == 0 || scalar.properties.generalCategory == .control
        || scalar.properties.generalCategory == .format
        || scalar.properties.generalCategory == .lineSeparator
        || scalar.properties.generalCategory == .paragraphSeparator
      {
        throw .invalidCharacters
      }
    }
    return ValidatedShortcutName(value: raw)
  }

  /// Parses raw stdout from `/usr/bin/shortcuts list`, stripping `\r\n`/`\n`,
  /// skipping blank/invalid lines, and deduplicating while preserving order.
  public static func parseListOutput(_ output: String) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []
    let scalars = output.unicodeScalars
    var lineStart = scalars.startIndex
    var index = scalars.startIndex
    while index <= scalars.endIndex {
      let atEnd = index == scalars.endIndex
      let isNewline = !atEnd && scalars[index] == "\n"
      if atEnd || isNewline {
        var lineEnd = index
        if lineEnd > lineStart && scalars[scalars.index(before: lineEnd)] == "\r" {
          lineEnd = scalars.index(before: lineEnd)
        }
        let candidate = String(scalars[lineStart..<lineEnd])
        if let validated = try? validate(candidate), seen.insert(validated.value).inserted {
          result.append(validated.value)
        }
        if atEnd { break }
        index = scalars.index(after: index)
        lineStart = index
      } else {
        index = scalars.index(after: index)
      }
    }
    return result
  }

  /// Builds a collision-free Command Palette key for a pinned shortcut.
  public static func commandKey(for name: String) -> String {
    let encoded = Data(name.utf8).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    return "run-shortcut:\(encoded)"
  }
}
