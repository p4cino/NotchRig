import DevHubCore
import Foundation

/// What the placeholders of one run stand for.
struct AgentTemplateValues: Hashable, Sendable {
  var ticket: AgentTicket?
  var prompt: String
  var worktree: String

  init(ticket: AgentTicket?, prompt: String, worktree: String) {
    self.ticket = ticket
    self.prompt = prompt
    self.worktree = worktree
  }

  init(task: AgentTask) {
    self.init(
      ticket: task.ticket, prompt: task.prompt, worktree: task.directory.path(percentEncoded: false)
    )
  }

  /// Made-up values for previewing a definition in Settings. Nothing from a real ticket.
  static var sample: AgentTemplateValues {
    AgentTemplateValues(
      ticket: IssueKey("APP-123").map {
        AgentTicket(
          key: $0, title: "Fix the login screen",
          details: "Steps to reproduce:\n1. Open the app\n2. Press “Sign in”")
      },
      prompt: "/openspec-propose app-123-fix-the-login-screen",
      worktree: "/Users/you/worktrees/APP-123")
  }
}

/// A command line with every placeholder filled in. Exactly what will run.
struct RenderedAgentCommand: Hashable, Sendable {
  let executable: String
  /// One element per argument template, in the same order. Never split, joined or re-read.
  let arguments: [String]
  let environmentNames: [String]
  let directory: String
  /// Placeholders whose value was too long and was cut.
  let cutPlaceholders: [AgentPlaceholder]
  /// The arguments as shown: the template's own text in full, and only a long value that a
  /// placeholder inserted shortened, with a marker. `nil` means the same as `arguments`.
  var displayArguments: [String]?

  /// Shown to the user before the first run and in the editor. One argument per line, in
  /// quotation marks, with every special character written out, so it cannot be misread as a
  /// shell command line or hide anything.
  var displayText: String {
    var lines = [
      L10n.format("Executable: %@", Self.quoted(executable)),
      L10n.format("Working directory: %@", Self.quoted(directory)),
    ]
    lines.append(
      arguments.isEmpty ? L10n.string("Arguments: none") : L10n.string("Arguments:"))
    for (index, argument) in (displayArguments ?? arguments).enumerated() {
      lines.append("  \(index + 1). \(Self.quoted(argument))")
    }
    lines.append(
      environmentNames.isEmpty
        ? L10n.string(
          "Environment: PATH, HOME and a few basics, plus variables Notch Hub itself sets")
        : L10n.format(
          "Environment: PATH, HOME and a few basics, plus %@, plus variables Notch Hub itself sets",
          environmentNames.joined(separator: ", ")))
    if !cutPlaceholders.isEmpty {
      lines.append(
        L10n.format(
          "Too long, so cut: %@", cutPlaceholders.map(\.token).joined(separator: ", ")))
    }
    return lines.joined(separator: "\n")
  }

  private static let displayLimit = 600

  /// Shortens a value that a placeholder inserted. Never used on the template's own text.
  static func abbreviated(_ value: String) -> String {
    let scalars = value.unicodeScalars
    guard scalars.count > displayLimit else { return value }
    var shown = String.UnicodeScalarView()
    shown.append(contentsOf: scalars.prefix(displayLimit))
    return String(shown)
      + L10n.format("[+%@ more characters, sent in full]", String(scalars.count - displayLimit))
  }

  /// Hebrew, Arabic and the other scripts written right to left.
  private static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
      true
    default: false
    }
  }

  /// JSON-style quoting, with everything that could mislead written out.
  static func quoted(_ text: String) -> String {
    var result = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": result += "\\\""
      case "\\": result += "\\\\"
      case "\n": result += "\\n"
      case "\r": result += "\\r"
      case "\t": result += "\\t"
      default:
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned,
          .nonspacingMark, .enclosingMark:
          result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
        default:
          // Right-to-left letters would reorder the quotes and numbers around them.
          if Self.isRightToLeft(scalar) {
            result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
          } else {
            result.unicodeScalars.append(scalar)
          }
        }
      }
    }
    return result + "\""
  }
}

enum CustomAgentRenderer {
  /// Longer text is cut, so one ticket cannot exceed what the system accepts for one run.
  static let maximumValueBytes = 100_000
  static let cutMarker = L10n.string("… [cut by Notch Hub]")

  /// Validates the definition and fills in its placeholders.
  ///
  /// The result has exactly one argument per template. A placeholder is replaced inside its own
  /// argument, and that is all: no splitting on spaces, no quoting, no evaluation, and no second
  /// pass over the inserted text.
  static func render(
    _ definition: CustomAgentDefinition, values: AgentTemplateValues
  ) throws(AgentError) -> RenderedAgentCommand {
    let issues = CustomAgentValidator.issues(in: definition)
    guard issues.isEmpty else {
      throw .invalidCustomAgent(issues.map(\.description).joined(separator: " "))
    }
    var cut: [AgentPlaceholder] = []
    var arguments: [String] = []
    var shownArguments: [String] = []
    var totalBytes = 0
    for template in definition.arguments {
      // Already validated, so this cannot fail. It cannot be skipped either.
      guard let segments = try? AgentTemplateParser.parse(template) else {
        throw .invalidCustomAgent(L10n.string("An argument could not be read."))
      }
      var argument = ""
      var shown = ""
      for segment in segments {
        switch segment {
        case .literal(let text):
          argument += text
          shown += text
        case .placeholder(let placeholder):
          let inserted = try value(of: placeholder, in: values, cut: &cut)
          argument += inserted
          shown += RenderedAgentCommand.abbreviated(inserted)
        }
        // Stops early: a template may repeat a long placeholder many times.
        // Each argument costs its bytes and a terminator, as `ProcessCommand.validate` counts them.
        if totalBytes + argument.utf8.count + 1 > ProcessCommand.maximumArgumentBytes {
          throw .invalidCustomAgent(
            L10n.string("The arguments are too long once the ticket text is filled in."))
        }
      }
      totalBytes += argument.utf8.count + 1
      arguments.append(argument)
      shownArguments.append(shown)
    }
    return RenderedAgentCommand(
      executable: definition.executable, arguments: arguments,
      environmentNames: definition.environmentNames, directory: values.worktree,
      cutPlaceholders: cut, displayArguments: shownArguments)
  }

  static func render(
    _ definition: CustomAgentDefinition, for task: AgentTask
  ) throws(AgentError) -> RenderedAgentCommand {
    try render(definition, values: AgentTemplateValues(task: task))
  }

  private static func value(
    of placeholder: AgentPlaceholder, in values: AgentTemplateValues, cut: inout [AgentPlaceholder]
  ) throws(AgentError) -> String {
    let text: String
    switch placeholder {
    case .ticketKey, .ticketTitle, .ticketDescription:
      guard let ticket = values.ticket else { throw .missingTicket }
      switch placeholder {
      case .ticketKey: text = ticket.key.description
      case .ticketTitle: text = ticket.title
      default: text = ticket.details
      }
    case .prompt: text = values.prompt
    case .worktree: text = values.worktree
    }
    let (clean, wasCut) = sanitized(text)
    if wasCut, !cut.contains(placeholder) { cut.append(placeholder) }
    return clean
  }

  /// A NUL byte would end the argument early in the kernel, so it is removed. Other characters
  /// are data and stay as they are.
  static func sanitized(_ text: String) -> (text: String, wasCut: Bool) {
    var scalars = String.UnicodeScalarView()
    var bytes = 0
    for scalar in text.unicodeScalars where scalar != "\0" {
      bytes += UTF8.width(scalar)
      if bytes > maximumValueBytes {
        scalars.append(contentsOf: cutMarker.unicodeScalars)
        return (String(scalars), true)
      }
      scalars.append(scalar)
    }
    return (String(scalars), false)
  }
}
