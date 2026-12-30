import Foundation

/// An agent the user added in Settings, without any code.
///
/// It is a program and an argument array, never a shell command line. Only names of environment
/// variables are stored, never their values, and nothing here is a secret.
struct CustomAgentDefinition: Identifiable, Hashable, Codable, Sendable {
  let id: String
  var name: String
  /// An absolute path. Whether it exists is checked when the agent runs, not when it is saved.
  var executable: String
  /// One template per argument. See `AgentPlaceholder` for what they may contain.
  var arguments: [String]
  /// Names of variables copied from Notch Hub's own environment. Everything else is left out.
  var environmentNames: [String]

  init(
    id: String = UUID().uuidString, name: String, executable: String, arguments: [String] = [],
    environmentNames: [String] = []
  ) {
    self.id = id
    self.name = name
    self.executable = executable
    self.arguments = arguments
    self.environmentNames = environmentNames
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    name = try container.decode(String.self, forKey: .name)
    executable = try container.decode(String.self, forKey: .executable)
    arguments = try container.decodeIfPresent([String].self, forKey: .arguments) ?? []
    environmentNames =
      try container.decodeIfPresent([String].self, forKey: .environmentNames) ?? []
  }

  /// Everything that decides what runs, and nothing else. A confirmation is valid only for the
  /// signature it was given for, so any edit of the program, the arguments or the environment
  /// asks again, while renaming does not.
  var signature: String {
    // Length-prefixed, so no choice of values can make two different definitions look alike.
    ([executable] + arguments + ["\u{1}"] + environmentNames)
      .map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
  }
}

enum CustomAgentIssue: Hashable, Sendable, CustomStringConvertible {
  case emptyName
  case nameTooLong
  case invalidID
  case duplicateID(String)
  case controlCharacters(field: String)
  case executableNotAbsolute
  case executableNotNormalized
  case tooManyArguments
  case emptyArgument(position: Int)
  case argumentTooLong(position: Int)
  case syntax(position: Int, AgentTemplateSyntaxError)
  case freeTextAtStart(position: Int)
  case freeTextAfterDash(position: Int)
  case invalidEnvironmentName(String)
  case duplicateEnvironmentName(String)
  case tooManyEnvironmentNames

  var description: String {
    switch self {
    case .emptyName: L10n.string("The name is empty.")
    case .nameTooLong:
      L10n.format(
        "The name is longer than %lld characters.", CustomAgentValidator.maximumNameLength)
    case .invalidID: L10n.string("The identifier is not valid.")
    case .duplicateID(let id):
      L10n.format("Another runner already uses the identifier “%@”.", id.logExcerpt)
    case .controlCharacters(let field):
      L10n.format("%@ contains a control or invisible character.", field)
    case .executableNotAbsolute:
      L10n.string("The executable must be an absolute path such as /usr/local/bin/tool.")
    case .executableNotNormalized:
      L10n.string(
        "The executable path must not contain “.” or “..” components or end with a slash.")
    case .tooManyArguments:
      L10n.format("There are more than %lld arguments.", CustomAgentValidator.maximumArguments)
    case .emptyArgument(let position): L10n.format("Argument %lld is empty.", position)
    case .argumentTooLong(let position): L10n.format("Argument %lld is too long.", position)
    case .syntax(let position, let error):
      L10n.format("Argument %1$lld: %2$@", position, String(describing: error))
    case .freeTextAtStart(let position):
      L10n.format(
        "Argument %lld starts with ticket text, which could become an option. Put “--” before it, or write the option and the value as one argument, such as --prompt={prompt}.",
        position)
    case .freeTextAfterDash(let position):
      L10n.format(
        "Argument %lld is an option that ends in ticket text. Attach the value with “=”, such as --prompt={prompt}, or put “--” before it.",
        position)
    case .invalidEnvironmentName(let name):
      L10n.format("“%@” is not an acceptable environment variable name.", name.logExcerpt)
    case .duplicateEnvironmentName(let name):
      L10n.format("“%@” is listed twice.", name.logExcerpt)
    case .tooManyEnvironmentNames:
      L10n.format(
        "There are more than %lld environment names.",
        CustomAgentValidator.maximumEnvironmentNames)
    }
  }
}

/// Checks a definition when it is saved, and again before every run.
enum CustomAgentValidator {
  static let maximumNameLength = 80
  static let maximumArguments = 64
  static let maximumArgumentLength = 4096
  static let maximumEnvironmentNames = 32
  /// The argument that ends option parsing in nearly every command-line parser.
  static let separator = "--"

  /// - Parameter reservedIDs: Identifiers of the other runners.
  static func issues(
    in definition: CustomAgentDefinition, reservedIDs: Set<String> = []
  ) -> [CustomAgentIssue] {
    var issues: [CustomAgentIssue] = []
    validateIdentity(definition, reservedIDs: reservedIDs, into: &issues)
    validateExecutable(definition.executable, into: &issues)
    validateArguments(definition.arguments, into: &issues)
    validateEnvironment(definition.environmentNames, into: &issues)
    return issues
  }

  // MARK: Identity

  private static func validateIdentity(
    _ definition: CustomAgentDefinition, reservedIDs: Set<String>,
    into issues: inout [CustomAgentIssue]
  ) {
    let name = definition.name.trimmingCharacters(in: .whitespaces)
    if name.isEmpty {
      issues.append(.emptyName)
    } else if name.unicodeScalars.count > maximumNameLength {
      issues.append(.nameTooLong)
    }
    if hasDisallowedCharacters(definition.name) {
      issues.append(.controlCharacters(field: L10n.string("The name")))
    }
    let id = definition.id
    if id.isEmpty || id.utf8.count > 64
      || !id.unicodeScalars.allSatisfy({
        $0.isASCII && (isLetterOrDigit($0) || "-_.".unicodeScalars.contains($0))
      })
    {
      issues.append(.invalidID)
    } else if reservedIDs.contains(id) {
      issues.append(.duplicateID(id))
    }
  }

  // MARK: Executable

  static func hasValidExecutablePath(_ path: String) -> Bool {
    var issues: [CustomAgentIssue] = []
    validateExecutable(path, into: &issues)
    return issues.isEmpty
  }

  private static func validateExecutable(_ path: String, into issues: inout [CustomAgentIssue]) {
    if hasDisallowedCharacters(path) {
      issues.append(.controlCharacters(field: L10n.string("The executable")))
    }
    guard path.unicodeScalars.first == "/", path.unicodeScalars.count > 1 else {
      issues.append(.executableNotAbsolute)
      return
    }
    let parts = path.unicodeScalars.split(
      separator: "/", omittingEmptySubsequences: false
    ).dropFirst().map { String($0) }
    if parts.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }) {
      issues.append(.executableNotNormalized)
    }
  }

  // MARK: Arguments

  private static func validateArguments(
    _ arguments: [String], into issues: inout [CustomAgentIssue]
  ) {
    if arguments.count > maximumArguments { issues.append(.tooManyArguments) }
    // Everything after the first lone `--` is a positional argument for the program.
    let separatorIndex = arguments.firstIndex(of: separator)
    for (index, argument) in arguments.enumerated() {
      let position = index + 1
      guard !argument.isEmpty else {
        issues.append(.emptyArgument(position: position))
        continue
      }
      if argument.unicodeScalars.count > maximumArgumentLength {
        issues.append(.argumentTooLong(position: position))
      }
      if hasDisallowedCharacters(argument) {
        issues.append(.controlCharacters(field: L10n.format("Argument %lld", position)))
      }
      let segments: [AgentTemplateSegment]
      do {
        segments = try AgentTemplateParser.parse(argument)
      } catch {
        issues.append(.syntax(position: position, error))
        continue
      }
      if let separatorIndex, index > separatorIndex { continue }
      if let issue = optionRisk(of: segments, position: position) { issues.append(issue) }
    }
  }

  /// Ticket text must not be able to begin an option. That holds if the argument starts with
  /// something fixed that is not a dash, or if it is an option with its value attached by `=`.
  /// Both are decided from the template, so no ticket can change the outcome.
  private static func optionRisk(
    of segments: [AgentTemplateSegment], position: Int
  ) -> CustomAgentIssue? {
    guard
      let firstFreeText = segments.firstIndex(where: {
        if case .placeholder(let placeholder) = $0 { placeholder.isFreeText } else { false }
      })
    else { return nil }
    guard firstFreeText > 0 else { return .freeTextAtStart(position: position) }
    // Scalars, not Characters: a combining mark after the dash must not hide it.
    guard case .literal(let first) = segments[0], first.unicodeScalars.first == "-" else {
      return nil
    }
    let fixedBefore = segments[..<firstFreeText].compactMap { segment -> String? in
      if case .literal(let text) = segment { text } else { nil }
    }.joined()
    return fixedBefore.unicodeScalars.contains("=") ? nil : .freeTextAfterDash(position: position)
  }

  // MARK: Environment

  private static func validateEnvironment(_ names: [String], into issues: inout [CustomAgentIssue])
  {
    if names.count > maximumEnvironmentNames { issues.append(.tooManyEnvironmentNames) }
    var seen: Set<String> = []
    for name in names {
      guard isAcceptableEnvironmentName(name) else {
        issues.append(.invalidEnvironmentName(name))
        continue
      }
      if !seen.insert(name).inserted { issues.append(.duplicateEnvironmentName(name)) }
    }
  }

  /// POSIX names only. The dynamic loader's variables and the ones that make an interpreter or a
  /// Git helper run code of the variable's choosing cannot be passed through.
  static func isAcceptableEnvironmentName(_ name: String) -> Bool {
    guard let first = name.unicodeScalars.first, name.utf8.count <= 128,
      first == "_" || (first.isASCII && isLetter(first)),
      name.unicodeScalars.allSatisfy({ $0 == "_" || (isLetterOrDigit($0) && $0.isASCII) })
    else { return false }
    let upper = name.uppercased()
    return !["DYLD_", "LD_"].contains { upper.hasPrefix($0) } && !riskyNames.contains(upper)
  }

  private static let riskyNames: Set<String> = [
    "NODE_OPTIONS", "BASH_ENV", "ENV", "PYTHONPATH", "PYTHONSTARTUP", "PERL5OPT", "PERL5LIB",
    "RUBYOPT", "RUBYLIB", "GIT_SSH_COMMAND", "GIT_ASKPASS", "GIT_EXTERNAL_DIFF",
    "GIT_PROXY_COMMAND", "PROMPT_COMMAND", "SHELLOPTS", "ZDOTDIR",
  ]

  // MARK: Characters

  /// Control characters, invisible formatting such as bidirectional overrides, and separators.
  static func hasDisallowedCharacters(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      switch scalar.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator: true
      default: false
      }
    }
  }

  private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
    ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
  }

  private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
    isLetter(scalar) || ("0"..."9").contains(scalar)
  }
}
