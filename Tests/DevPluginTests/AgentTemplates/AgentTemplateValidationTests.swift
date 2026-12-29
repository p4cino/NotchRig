import Foundation
import Testing

@testable import PluginAIAgents

struct AgentTemplateValidationTests {
  private func definition(
    id: String = "my-agent", name: String = "My Agent", executable: String = "/usr/local/bin/tool",
    arguments: [String] = ["run", "--", "{prompt}"], environment: [String] = []
  ) -> CustomAgentDefinition {
    CustomAgentDefinition(
      id: id, name: name, executable: executable, arguments: arguments,
      environmentNames: environment)
  }

  private func issues(
    _ definition: CustomAgentDefinition, reserved: Set<String> = []
  ) -> [CustomAgentIssue] {
    CustomAgentValidator.issues(in: definition, reservedIDs: reserved)
  }

  @Test func aSensibleDefinitionIsValid() {
    #expect(issues(definition()).isEmpty)
    #expect(issues(definition(arguments: [])).isEmpty)
    #expect(issues(definition(environment: ["MY_HOST", "_x1"])).isEmpty)
  }

  // MARK: Name and identifier

  @Test(arguments: ["", "   ", "\t"])
  func rejectsEmptyNames(name: String) {
    #expect(issues(definition(name: name)).contains(.emptyName))
  }

  @Test func rejectsLongNamesAndControlCharacters() {
    #expect(issues(definition(name: String(repeating: "a", count: 81))).contains(.nameTooLong))
    #expect(
      issues(definition(name: "A\nB")).contains(.controlCharacters(field: "The name")))
    #expect(
      issues(definition(name: "A\u{202E}B")).contains(.controlCharacters(field: "The name")))
    #expect(issues(definition(name: "Zażółć 🦄")).isEmpty)
  }

  @Test(arguments: ["", "a b", "a/b", "żó", "a\nb", String(repeating: "a", count: 65)])
  func rejectsMalformedIdentifiers(id: String) {
    #expect(issues(definition(id: id)).contains(.invalidID))
  }

  @Test func rejectsDuplicateIdentifiers() {
    #expect(issues(definition(id: "claude"), reserved: ["claude"]) == [.duplicateID("claude")])
    #expect(issues(definition(id: "mine"), reserved: ["claude"]).isEmpty)
  }

  // MARK: Executable

  @Test(arguments: ["", "tool", "bin/tool", "./tool", "~/bin/tool", "relative/../tool", "/"])
  func rejectsExecutablesThatAreNotAbsolute(path: String) {
    #expect(issues(definition(executable: path)).contains(.executableNotAbsolute))
  }

  @Test(arguments: ["/usr/../bin/tool", "/usr/./bin/tool", "/usr/bin/", "/usr//bin/tool", "/.."])
  func rejectsExecutablesThatAreNotNormalized(path: String) {
    #expect(issues(definition(executable: path)).contains(.executableNotNormalized))
  }

  @Test func rejectsControlCharactersInThePath() {
    #expect(
      issues(definition(executable: "/bin/to\0ol")).contains(
        .controlCharacters(field: "The executable")))
    #expect(
      issues(definition(executable: "/bin/to\nol")).contains(
        .controlCharacters(field: "The executable")))
  }

  @Test func doesNotLookAtTheDisk() {
    // Existence is checked when the agent runs, so saving works for a tool installed later.
    #expect(issues(definition(executable: "/does/not/exist/\(UUID().uuidString)")).isEmpty)
  }

  // MARK: Arguments

  @Test func rejectsBadArguments() {
    #expect(issues(definition(arguments: ["ok", ""])).contains(.emptyArgument(position: 2)))
    #expect(
      issues(definition(arguments: ["a\nb"])).contains(.controlCharacters(field: "Argument 1")))
    #expect(
      issues(definition(arguments: ["a\0b"])).contains(.controlCharacters(field: "Argument 1")))
    #expect(
      issues(definition(arguments: ["a\tb"])).contains(.controlCharacters(field: "Argument 1")))
    #expect(
      issues(definition(arguments: [String(repeating: "a", count: 4097)]))
        .contains(.argumentTooLong(position: 1)))
    #expect(
      issues(definition(arguments: Array(repeating: "a", count: 65))).contains(.tooManyArguments))
  }

  @Test func rejectsUnknownPlaceholdersAndBadBraces() {
    #expect(
      issues(definition(arguments: ["--x={nope}"]))
        == [.syntax(position: 1, .unknownPlaceholder("nope"))])
    #expect(
      issues(definition(arguments: ["{prompt"])) == [.syntax(position: 1, .unterminatedPlaceholder)]
    )
    #expect(
      issues(definition(arguments: ["a", "b}"])) == [.syntax(position: 2, .strayClosingBrace)])
  }

  // MARK: Ticket text cannot start an option

  @Test(arguments: ["{prompt}", "{ticket.title}", "{ticket.description}", "{prompt} more"])
  func freeTextAtTheStartNeedsTheSeparator(argument: String) {
    #expect(issues(definition(arguments: [argument])) == [.freeTextAtStart(position: 1)])
    #expect(issues(definition(arguments: ["--flag", argument])) == [.freeTextAtStart(position: 2)])
    #expect(issues(definition(arguments: ["--", argument])).isEmpty)
    #expect(issues(definition(arguments: ["exec", "--", "--json", argument])).isEmpty)
    // A separator that comes too late protects nothing before it.
    #expect(
      issues(definition(arguments: [argument, "--"])) == [.freeTextAtStart(position: 1)])
  }

  @Test func theSeparatorMustBeAloneInItsArgument() {
    #expect(
      issues(definition(arguments: ["--x", "{prompt}"])) == [.freeTextAtStart(position: 2)])
    #expect(
      issues(definition(arguments: ["--{{", "{prompt}"])) == [.freeTextAtStart(position: 2)])
    #expect(
      issues(definition(arguments: ["{{--}}", "{prompt}"])) == [.freeTextAtStart(position: 2)])
  }

  @Test(arguments: [
    "-{prompt}", "--{prompt}", "-p{prompt}", "--prompt{prompt}", "-x{worktree}{prompt}",
  ])
  func anOptionMustAttachItsValueWithEquals(argument: String) {
    #expect(issues(definition(arguments: [argument])) == [.freeTextAfterDash(position: 1)])
  }

  @Test(arguments: [
    "--prompt={prompt}", "-p={prompt}", "--title={ticket.title}", "--a=b{ticket.description}",
    "--dir={worktree}/{prompt}", "Task: {prompt}", "x{prompt}", "{ticket.key}: {prompt}x",
    "--key={ticket.key}", "{{-}}{prompt}",
  ])
  func safeShapes(argument: String) {
    #expect(issues(definition(arguments: [argument])).isEmpty)
  }

  @Test(arguments: [
    "-\u{301}{prompt}", "-\u{FE0F}{prompt}", "-\u{1F3FB}{prompt}", "--\u{301}{prompt}",
  ])
  func aMarkAfterTheDashDoesNotHideTheOption(argument: String) {
    // "-" plus a combining mark is one Character in Swift, but the program sees a dash first.
    #expect(issues(definition(arguments: [argument])) == [.freeTextAfterDash(position: 1)])
    #expect(
      issues(definition(arguments: ["-\u{301}={prompt}"])).isEmpty)
  }

  @Test func keyAndWorktreeAreSafeAnywhere() {
    // An issue key starts with a capital letter and a worktree path with a slash.
    #expect(issues(definition(arguments: ["--ticket", "{ticket.key}", "{worktree}"])).isEmpty)
    #expect(issues(definition(arguments: ["{ticket.key}"])).isEmpty)
  }

  // MARK: Environment

  @Test(arguments: [
    "", "1A", "A-B", "A B", "A=B", "żółw", "A\nB", "DYLD_INSERT_LIBRARIES", "ld_preload",
    "LD_LIBRARY_PATH",
  ])
  func rejectsEnvironmentNames(name: String) {
    #expect(issues(definition(environment: [name])) == [.invalidEnvironmentName(name)])
  }

  @Test func rejectsDuplicateAndTooManyEnvironmentNames() {
    #expect(issues(definition(environment: ["A", "B", "A"])) == [.duplicateEnvironmentName("A")])
    let many = (0...32).map { "V\($0)" }
    #expect(issues(definition(environment: many)) == [.tooManyEnvironmentNames])
  }

  // MARK: Configuration

  @Test func configurationSavesOnlyValidDefinitions() {
    var configuration = AgentsConfiguration()
    let bad = definition(executable: "tool")
    #expect(configuration.saveCustomAgent(bad) == [.executableNotAbsolute])
    #expect(configuration.customAgents.isEmpty)
    #expect(configuration.saveCustomAgent(definition()).isEmpty)
    #expect(configuration.customAgents.map(\.id) == ["my-agent"])
  }

  @Test func configurationRefusesIdentifiersOfBuiltInRunnersAndOtherCustomAgents() {
    var configuration = AgentsConfiguration()
    #expect(configuration.saveCustomAgent(definition(id: "claude")) == [.duplicateID("claude")])
    #expect(configuration.saveCustomAgent(definition(id: "a")).isEmpty)
    #expect(configuration.saveCustomAgent(definition(id: "b")).isEmpty)
    // Saving "a" again is an edit, not a duplicate.
    #expect(configuration.saveCustomAgent(definition(id: "a", name: "Renamed")).isEmpty)
    #expect(configuration.customAgents.map(\.name) == ["Renamed", "My Agent"])
    #expect(!configuration.reservedIDs(excluding: "a").contains("a"))
    #expect(configuration.reservedIDs().isSuperset(of: ["claude", "cursor", "codex", "a", "b"]))
  }

  @Test func aNewDefinitionNeverInheritsAnOrphanedApproval() {
    var configuration = AgentsConfiguration()
    configuration.confirmedCustomAgents["my-agent"] = definition().signature
    #expect(configuration.isConfirmed(definition()))
    configuration.saveCustomAgent(definition())
    #expect(!configuration.isConfirmed(definition()))
  }

  @Test func theSignatureCoversWhatRunsAndNothingElse() {
    let base = definition()
    #expect(base.signature == definition(name: "Another name").signature)
    #expect(base.signature != definition(executable: "/usr/local/bin/other").signature)
    #expect(base.signature != definition(arguments: ["run", "--", "{ticket.title}"]).signature)
    #expect(base.signature != definition(environment: ["HOME"]).signature)
    // Moving text between arguments changes the command, so it must change the signature.
    #expect(
      definition(arguments: ["a b"]).signature != definition(arguments: ["a", "b"]).signature)
    #expect(
      definition(arguments: ["a", "b"], environment: []).signature
        != definition(arguments: ["a"], environment: ["b"]).signature)
  }

  @Test func confirmationsFollowTheSignature() {
    var configuration = AgentsConfiguration()
    let original = definition()
    configuration.saveCustomAgent(original)
    #expect(!configuration.isConfirmed(original))
    configuration.confirm(original)
    #expect(configuration.isConfirmed(original))

    configuration.saveCustomAgent(definition(name: "Renamed"))
    #expect(configuration.isConfirmed(definition(name: "Renamed")))

    let edited = definition(name: "Renamed", arguments: ["--", "{prompt}"])
    configuration.saveCustomAgent(edited)
    #expect(!configuration.isConfirmed(edited))
    #expect(configuration.confirmedCustomAgents.isEmpty)

    configuration.confirm(edited)
    configuration.removeCustomAgent(id: edited.id)
    #expect(configuration.customAgents.isEmpty)
    #expect(configuration.confirmedCustomAgents.isEmpty)
  }

  @Test func configurationRoundTripsAndToleratesDamage() throws {
    var configuration = AgentsConfiguration()
    configuration.saveCustomAgent(definition(environment: ["MY_HOST"]))
    configuration.confirm(definition(environment: ["MY_HOST"]))
    let data = try JSONEncoder().encode(configuration)
    #expect(try JSONDecoder().decode(AgentsConfiguration.self, from: data) == configuration)

    let json = """
      {"customAgents":[{"id":"x","name":"X","executable":"/bin/x"},{"id":1}],
       "confirmedCustomAgents":"broken"}
      """
    let decoded = try JSONDecoder().decode(AgentsConfiguration.self, from: Data(json.utf8))
    #expect(
      decoded.customAgents == [CustomAgentDefinition(id: "x", name: "X", executable: "/bin/x")])
    #expect(decoded.confirmedCustomAgents.isEmpty)
    // Older settings without the new keys.
    let old = try JSONDecoder().decode(AgentsConfiguration.self, from: Data("{}".utf8))
    #expect(old.customAgents.isEmpty)
  }

  @Test func loadingDoesNotValidate() throws {
    // A hand-edited definition survives loading. It is refused when it would run.
    let json =
      #"{"customAgents":[{"id":"x","name":"","executable":"relative","arguments":["{prompt}"]}]}"#
    let decoded = try JSONDecoder().decode(AgentsConfiguration.self, from: Data(json.utf8))
    #expect(decoded.customAgents.count == 1)
    #expect(!CustomAgentValidator.issues(in: decoded.customAgents[0]).isEmpty)
  }
}
