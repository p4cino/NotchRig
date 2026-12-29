import Foundation

/// Errors thrown when parsing or validating a terminal command before launch.
/// Messages never echo raw command text or arguments.
enum TerminalParseError: Error, Equatable, Sendable {
  case emptyCommand
  case commandTooLong
  case containsInvalidControlCharacter
  case unclosedQuote
  case trailingBackslash
  case relativeExecutablePath
  case executableNotFound
  case shellUnavailable
  case shellModeMismatch(expectedShellMode: Bool)

  var userMessage: String {
    switch self {
    case .emptyCommand:
      L10n.string("Enter a command to run.")
    case .commandTooLong:
      L10n.string("Command exceeds the 16 KiB limit.")
    case .containsInvalidControlCharacter:
      L10n.string("Command contains invalid control characters.")
    case .unclosedQuote:
      L10n.string("Command has an unclosed quote.")
    case .trailingBackslash:
      L10n.string("Command ends with an unescaped backslash.")
    case .relativeExecutablePath:
      L10n.string("Use a command name from PATH or an absolute path in direct mode.")
    case .executableNotFound:
      L10n.string("Executable not found or not executable.")
    case .shellUnavailable:
      L10n.string("/bin/zsh is unavailable on this system.")
    case .shellModeMismatch(let expectedShellMode):
      if expectedShellMode {
        L10n.string(
          "This command was saved for Shell Mode. Enable Shell Mode in Settings to run it.")
      } else {
        L10n.string(
          "This command was saved for direct argv mode. Disable Shell Mode in Settings to run it.")
      }
    }
  }
}

/// Pure tokenizer and executable resolver for direct argv mode and explicit opt-in shell mode.
enum TerminalCommandParser {
  static let maximumCommandBytes = 16_384
  static let shellExecutablePath = "/bin/zsh"

  /// Tokenizes a command line into an argv array without performing shell expansion, globbing,
  /// variable substitution, or operator interpretation.
  ///
  /// - Single quotes preserve every character literally until the closing `'`.
  /// - Double quotes preserve whitespace and treat `\"`, `\\`, `\$`, and `` \` `` as escapes;
  ///   other `\x` sequences are kept verbatim (POSIX double-quote rule).
  /// - Outside quotes, `\` escapes the next character.
  static func tokenize(_ input: String) throws(TerminalParseError) -> [String] {
    guard input.utf8.count <= maximumCommandBytes else {
      throw .commandTooLong
    }
    guard !input.utf8.contains(0), !input.contains("\n"), !input.contains("\r") else {
      throw .containsInvalidControlCharacter
    }

    var arguments: [String] = []
    var current = ""
    var hasToken = false
    var index = input.startIndex

    while index < input.endIndex {
      let char = input[index]

      if char.isWhitespace {
        if hasToken {
          arguments.append(current)
          current = ""
          hasToken = false
        }
        index = input.index(after: index)
        continue
      }

      if char == "'" {
        hasToken = true
        index = input.index(after: index)
        var closed = false
        while index < input.endIndex {
          let inner = input[index]
          if inner == "'" {
            closed = true
            index = input.index(after: index)
            break
          }
          current.append(inner)
          index = input.index(after: index)
        }
        guard closed else { throw .unclosedQuote }
        continue
      }

      if char == "\"" {
        hasToken = true
        index = input.index(after: index)
        var closed = false
        while index < input.endIndex {
          let inner = input[index]
          if inner == "\"" {
            closed = true
            index = input.index(after: index)
            break
          }
          if inner == "\\" {
            let nextIndex = input.index(after: index)
            guard nextIndex < input.endIndex else { throw .unclosedQuote }
            let escaped = input[nextIndex]
            if escaped == "\"" || escaped == "\\" || escaped == "$" || escaped == "`" {
              current.append(escaped)
            } else {
              current.append("\\")
              current.append(escaped)
            }
            index = input.index(after: nextIndex)
            continue
          }
          current.append(inner)
          index = input.index(after: index)
        }
        guard closed else { throw .unclosedQuote }
        continue
      }

      if char == "\\" {
        let nextIndex = input.index(after: index)
        guard nextIndex < input.endIndex else { throw .trailingBackslash }
        hasToken = true
        current.append(input[nextIndex])
        index = input.index(after: nextIndex)
        continue
      }

      hasToken = true
      current.append(char)
      index = input.index(after: index)
    }

    if hasToken {
      arguments.append(current)
    }

    guard let executable = arguments.first else {
      throw .emptyCommand
    }
    guard !executable.isEmpty else {
      throw .emptyCommand
    }
    return arguments
  }

  /// Resolves an executable in direct argv mode to an absolute regular executable file path.
  static func resolveExecutable(
    _ name: String,
    searchPath: [String],
    validator: any TerminalDirectoryValidator
  ) throws(TerminalParseError) -> String {
    guard !name.isEmpty else { throw .emptyCommand }
    guard !name.utf8.contains(0) else { throw .containsInvalidControlCharacter }

    if name.hasPrefix("/") {
      guard validator.isExecutableRegularFile(path: name) else {
        throw .executableNotFound
      }
      return name
    }

    guard !name.contains("/") else {
      throw .relativeExecutablePath
    }

    for directory in searchPath where directory.hasPrefix("/") && !directory.isEmpty {
      let candidate = directory.hasSuffix("/") ? "\(directory)\(name)" : "\(directory)/\(name)"
      if validator.isExecutableRegularFile(path: candidate) {
        return candidate
      }
    }
    throw .executableNotFound
  }

  /// Builds a validated `TerminalProcessSpec` for either direct argv mode or explicit shell mode.
  static func buildSpec(
    command: String,
    shellMode: Bool,
    workingDirectory: String,
    environment: [String: String],
    validator: any TerminalDirectoryValidator
  ) throws(TerminalParseError) -> TerminalProcessSpec {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw .emptyCommand }
    guard command.utf8.count <= maximumCommandBytes else { throw .commandTooLong }
    guard !command.utf8.contains(0) else { throw .containsInvalidControlCharacter }

    if shellMode {
      guard validator.isExecutableRegularFile(path: shellExecutablePath) else {
        throw .shellUnavailable
      }
      return TerminalProcessSpec(
        executable: shellExecutablePath,
        arguments: ["-c", command],
        workingDirectory: workingDirectory,
        environment: environment,
        usedShellMode: true
      )
    }

    let tokens = try tokenize(command)
    let searchPath = TerminalEnvironment.searchPathEntries(from: environment)
    let executable = try resolveExecutable(
      tokens[0], searchPath: searchPath, validator: validator)
    return TerminalProcessSpec(
      executable: executable,
      arguments: Array(tokens.dropFirst()),
      workingDirectory: workingDirectory,
      environment: environment,
      usedShellMode: false
    )
  }
}
