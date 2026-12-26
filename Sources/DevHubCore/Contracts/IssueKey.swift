import Foundation

/// A validated Jira issue key such as `APP-123`.
///
/// It names a directory and part of a Git branch, so nothing outside `[A-Z0-9_-]` gets through:
/// no path separators, no `..` and no leading dash.
public struct IssueKey: Hashable, Sendable, CustomStringConvertible {
  public let projectPrefix: String
  public let number: String

  public init?(_ rawValue: String) {
    let parts = rawValue.split(separator: "-", omittingEmptySubsequences: false)
    guard
      parts.count == 2,
      Self.isValidPrefix(String(parts[0])),
      (1...12).contains(parts[1].count),
      parts[1].utf8.allSatisfy({ (0x30...0x39).contains($0) })
    else { return nil }
    projectPrefix = String(parts[0])
    number = String(parts[1])
  }

  public var description: String { "\(projectPrefix)-\(number)" }

  public static func isValidPrefix(_ prefix: String) -> Bool {
    guard let first = prefix.utf8.first, (0x41...0x5A).contains(first), prefix.utf8.count <= 32
    else { return false }
    return prefix.utf8.allSatisfy {
      (0x41...0x5A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x5F
    }
  }
}

/// Lowercase ASCII words joined by dashes, for branch and OpenSpec change names.
public enum Slug {
  public static let maximumLength = 40

  /// Never empty: text without any Latin letters or digits becomes `task`.
  public static func make(from text: String) -> String {
    let folded =
      text
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      // "ł" is a separate letter rather than "l" with a diacritic, so folding keeps it.
      .replacingOccurrences(of: "ł", with: "l")
      .lowercased()
    let words = folded.split { character in
      guard let ascii = character.asciiValue else { return true }
      return !(0x61...0x7A).contains(ascii) && !(0x30...0x39).contains(ascii)
    }
    var slug = ""
    for word in words {
      let candidate = slug.isEmpty ? String(word) : "\(slug)-\(word)"
      guard candidate.count <= maximumLength else { break }
      slug = candidate
    }
    if slug.isEmpty, let first = words.first {
      slug = String(first.prefix(maximumLength))
    }
    return slug.isEmpty ? "task" : slug
  }
}
