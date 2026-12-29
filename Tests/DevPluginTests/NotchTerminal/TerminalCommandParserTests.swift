import Foundation
import Testing

@testable import PluginNotchTerminal

@Suite("NotchTerminalCommandParser")
struct NotchTerminalCommandParserTests {
  @Test("Tokenizes direct argv without shell interpolation")
  func directArgvLiteralOperators() throws {
    let tokens = try TerminalCommandParser.tokenize("echo hello; rm -rf / && $(id) `whoami`")
    #expect(tokens == ["echo", "hello;", "rm", "-rf", "/", "&&", "$(id)", "`whoami`"])
  }

  @Test("Handles single quotes, double quotes, escapes, and empty argument")
  func quotesAndEscapes() throws {
    let tokens = try TerminalCommandParser.tokenize(
      #"git commit -m "hello \"world\" \\ \$HOME \a" '' 'a b'"#
    )
    #expect(tokens == ["git", "commit", "-m", #"hello "world" \ $HOME \a"#, "", "a b"])

    let emptyMsg = try TerminalCommandParser.tokenize(#"git commit -m """#)
    #expect(emptyMsg == ["git", "commit", "-m", ""])
  }

  @Test("Rejects empty command, unclosed quotes, trailing backslash, NUL, newlines, and >16 KiB")
  func rejectsInvalidCommands() {
    #expect(throws: TerminalParseError.emptyCommand) {
      try TerminalCommandParser.tokenize("")
    }
    #expect(throws: TerminalParseError.emptyCommand) {
      try TerminalCommandParser.tokenize("   ")
    }
    #expect(throws: TerminalParseError.emptyCommand) {
      try TerminalCommandParser.tokenize("\"\" arg")
    }
    #expect(throws: TerminalParseError.unclosedQuote) {
      try TerminalCommandParser.tokenize("echo 'unclosed")
    }
    #expect(throws: TerminalParseError.unclosedQuote) {
      try TerminalCommandParser.tokenize("echo \"unclosed\\")
    }
    #expect(throws: TerminalParseError.trailingBackslash) {
      try TerminalCommandParser.tokenize("echo trailing\\")
    }
    #expect(throws: TerminalParseError.containsInvalidControlCharacter) {
      try TerminalCommandParser.tokenize("echo a\0b")
    }
    #expect(throws: TerminalParseError.containsInvalidControlCharacter) {
      try TerminalCommandParser.tokenize("echo a\nb")
    }
    let oversized = String(repeating: "a", count: TerminalCommandParser.maximumCommandBytes + 1)
    #expect(throws: TerminalParseError.commandTooLong) {
      try TerminalCommandParser.tokenize(oversized)
    }
  }

  @Test("Resolves bare names in sanitized PATH and rejects relative paths with slash")
  func executableResolution() throws {
    let validator = NotchTerminalFakeDirectoryValidator()
    let env = TerminalEnvironment.sanitizedEnvironment(from: [
      "HOME": "/Users/tester",
      "PATH": "::relative/bin:.:/bad\0entry:/usr/bin:/bin",
      "SECRET": "nope",
    ])
    #expect(env["SECRET"] == nil)
    #expect(env["TERM"] == "dumb")
    #expect(env["PATH"] == "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin")

    let spec = try TerminalCommandParser.buildSpec(
      command: "git status",
      shellMode: false,
      workingDirectory: "/Users/tester",
      environment: env,
      validator: validator
    )
    #expect(spec.executable == "/usr/bin/git")
    #expect(spec.arguments == ["status"])
    #expect(!spec.usedShellMode)

    #expect(throws: TerminalParseError.relativeExecutablePath) {
      try TerminalCommandParser.buildSpec(
        command: "./script.sh",
        shellMode: false,
        workingDirectory: "/Users/tester",
        environment: env,
        validator: validator
      )
    }
  }

  @Test("Builds /bin/zsh -c spec only when shellMode is explicitly enabled")
  func shellModeSpec() throws {
    let validator = NotchTerminalFakeDirectoryValidator()
    let env = TerminalEnvironment.sanitizedEnvironment(from: ["HOME": "/Users/tester"])
    let spec = try TerminalCommandParser.buildSpec(
      command: "echo hi | cat",
      shellMode: true,
      workingDirectory: "/Users/tester",
      environment: env,
      validator: validator
    )
    #expect(spec.executable == "/bin/zsh")
    #expect(spec.arguments == ["-c", "echo hi | cat"])
    #expect(spec.usedShellMode)
  }

  @Test("Validates working directory and expands tilde")
  func workingDirectoryValidation() throws {
    let validator = NotchTerminalFakeDirectoryValidator()
    let host = ["HOME": "/Users/tester"]
    let expanded = try TerminalEnvironment.validateWorkingDirectory(
      "~", hostEnvironment: host, validator: validator)
    #expect(expanded == "/Users/tester")

    #expect(throws: TerminalEnvironmentError.self) {
      try TerminalEnvironment.validateWorkingDirectory(
        "/does/not/exist", hostEnvironment: host, validator: validator)
    }
    #expect(throws: TerminalEnvironmentError.self) {
      try TerminalEnvironment.validateWorkingDirectory(
        "relative/dir", hostEnvironment: host, validator: validator)
    }
  }
}
