import Testing

@testable import PluginAIAgents

struct AgentTemplateSyntaxTests {
  @Test func splitsLiteralsAndPlaceholders() throws {
    #expect(
      try AgentTemplateParser.parse("--title={ticket.title}!")
        == [.literal("--title="), .placeholder(.ticketTitle), .literal("!")])
    #expect(try AgentTemplateParser.parse("{prompt}") == [.placeholder(.prompt)])
    #expect(try AgentTemplateParser.parse("") == [])
    #expect(
      try AgentTemplateParser.parse("{ticket.key}{ticket.description}{worktree}")
        == [.placeholder(.ticketKey), .placeholder(.ticketDescription), .placeholder(.worktree)])
  }

  @Test func doubledBracesAreLiteral() throws {
    #expect(try AgentTemplateParser.parse("{{prompt}}") == [.literal("{prompt}")])
    #expect(try AgentTemplateParser.parse(#"{{"a":1}}"#) == [.literal(#"{"a":1}"#)])
    #expect(
      try AgentTemplateParser.parse("{{{prompt}}}")
        == [.literal("{"), .placeholder(.prompt), .literal("}")])
  }

  @Test(arguments: [
    ("{unknown}", AgentTemplateSyntaxError.unknownPlaceholder("unknown")),
    ("{Prompt}", .unknownPlaceholder("Prompt")),
    ("{ prompt }", .unknownPlaceholder(" prompt ")),
    ("{ticket}", .unknownPlaceholder("ticket")),
    ("{}", .unknownPlaceholder("")),
    ("{a{prompt}", .unknownPlaceholder("a{prompt")),
    ("{prompt", .unterminatedPlaceholder),
    ("x {", .unterminatedPlaceholder),
    ("prompt}", .strayClosingBrace),
    ("}", .strayClosingBrace),
    ("{prompt}}", .strayClosingBrace),
  ])
  func rejectsMalformedTemplates(template: String, expected: AgentTemplateSyntaxError) {
    #expect(throws: expected) { try AgentTemplateParser.parse(template) }
  }

  @Test func onlyTextFromOtherPeopleIsFreeText() {
    let free = AgentPlaceholder.allCases.filter(\.isFreeText)
    #expect(Set(free) == [.ticketTitle, .ticketDescription, .prompt])
    #expect(Set(AgentPlaceholder.allCases.map(\.token)).count == AgentPlaceholder.allCases.count)
  }

  @Test func unknownNameInTheMessageIsSafeToShow() {
    let hostile = "\u{1B}[31m\u{202E}" + String(repeating: "x", count: 500)
    let text = AgentTemplateSyntaxError.unknownPlaceholder(hostile).description
    #expect(!text.unicodeScalars.contains("\u{1B}"))
    #expect(!text.unicodeScalars.contains("\u{202E}"))
    #expect(text.count < 300)
  }
}
