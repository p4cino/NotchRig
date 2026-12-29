import Foundation

/// A value a user-defined agent's argument may contain, written `{name}`.
enum AgentPlaceholder: String, CaseIterable, Hashable, Sendable {
  case ticketKey = "ticket.key"
  case ticketTitle = "ticket.title"
  case ticketDescription = "ticket.description"
  case prompt
  case worktree

  var token: String { "{\(rawValue)}" }

  /// Text that somebody else wrote, or that was built from it. It can start with a dash, hold
  /// newlines and say anything, so it may only appear where it cannot become an option.
  ///
  /// The other two are safe by construction: an `IssueKey` starts with a capital letter, and the
  /// worktree path is absolute.
  var isFreeText: Bool {
    switch self {
    case .ticketTitle, .ticketDescription, .prompt: true
    case .ticketKey, .worktree: false
    }
  }
}

enum AgentTemplateSegment: Hashable, Sendable {
  case literal(String)
  case placeholder(AgentPlaceholder)
}

enum AgentTemplateSyntaxError: Error, Hashable, Sendable, CustomStringConvertible {
  case unknownPlaceholder(String)
  case unterminatedPlaceholder
  case strayClosingBrace

  var description: String {
    switch self {
    case .unknownPlaceholder(let name):
      L10n.format(
        "unknown placeholder {%1$@}. Known: %2$@",
        name.sanitizedForDisplay.truncated(to: 40),
        AgentPlaceholder.allCases.map(\.token).joined(separator: ", "))
    case .unterminatedPlaceholder:
      L10n.string("a “{” without a closing “}” (write “{{” for a literal brace)")
    case .strayClosingBrace:
      L10n.string("a “}” without an opening “{” (write “}}” for a literal brace)")
    }
  }
}

/// Splits one argument template into literal text and placeholders.
///
/// The template is read once from left to right. What a placeholder stands for is never read
/// again, so a title that contains `{prompt}` stays a title. `{{` and `}}` are literal braces.
enum AgentTemplateParser {
  static func parse(_ template: String) throws(AgentTemplateSyntaxError) -> [AgentTemplateSegment] {
    let scalars = Array(template.unicodeScalars)
    var segments: [AgentTemplateSegment] = []
    var literal = String.UnicodeScalarView()
    func flush() {
      if !literal.isEmpty {
        segments.append(.literal(String(literal)))
        literal = String.UnicodeScalarView()
      }
    }
    var index = 0
    while index < scalars.count {
      let scalar = scalars[index]
      let next = index + 1 < scalars.count ? scalars[index + 1] : nil
      switch scalar {
      case "{" where next == "{":
        literal.append("{")
        index += 2
      case "{":
        guard let close = scalars[(index + 1)...].firstIndex(of: "}") else {
          throw .unterminatedPlaceholder
        }
        var name = String.UnicodeScalarView()
        name.append(contentsOf: scalars[(index + 1)..<close])
        guard let placeholder = AgentPlaceholder(rawValue: String(name)) else {
          throw .unknownPlaceholder(String(name))
        }
        flush()
        segments.append(.placeholder(placeholder))
        index = close + 1
      case "}" where next == "}":
        literal.append("}")
        index += 2
      case "}":
        throw .strayClosingBrace
      default:
        literal.append(scalar)
        index += 1
      }
    }
    flush()
    return segments
  }
}
