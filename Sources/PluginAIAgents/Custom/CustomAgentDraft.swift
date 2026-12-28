import Foundation

/// A definition as the editor holds it, with text fields instead of arrays. Checking and
/// previewing happen here, with no view and nothing launched, so tests reach all of it.
struct CustomAgentDraft: Hashable, Sendable {
  var id: String
  var name: String
  var executable: String
  /// One argument per line. A blank line is not an argument.
  var argumentsText: String
  /// One name per line, or separated by commas or spaces.
  var environmentText: String

  init(
    id: String = UUID().uuidString, name: String = "", executable: String = "",
    argumentsText: String = "", environmentText: String = ""
  ) {
    self.id = id
    self.name = name
    self.executable = executable
    self.argumentsText = argumentsText
    self.environmentText = environmentText
  }

  init(_ definition: CustomAgentDefinition) {
    self.init(
      id: definition.id, name: definition.name, executable: definition.executable,
      argumentsText: definition.arguments.joined(separator: "\n"),
      environmentText: definition.environmentNames.joined(separator: "\n"))
  }

  /// What would be saved. Surrounding spaces of names are removed; arguments are kept exactly.
  var definition: CustomAgentDefinition {
    CustomAgentDefinition(
      id: id, name: name.trimmingCharacters(in: .whitespaces),
      executable: executable.trimmingCharacters(in: .whitespaces),
      // `isNewline` also covers "\r\n", which is one Character and would not equal "\n".
      arguments: argumentsText.split(whereSeparator: \.isNewline).map(String.init),
      environmentNames:
        environmentText
        .split(whereSeparator: { $0.isNewline || $0 == "," || $0 == " " || $0 == "\t" })
        .map(String.init))
  }

  func issues(reservedIDs: Set<String> = []) -> [CustomAgentIssue] {
    CustomAgentValidator.issues(in: definition, reservedIDs: reservedIDs)
  }

  /// The command line that would run with made-up ticket values, or why it cannot be built.
  /// Pure: it starts nothing and reads nothing from disk.
  func preview() -> Result<RenderedAgentCommand, AgentError> {
    do {
      return .success(try CustomAgentRenderer.render(definition, values: .sample))
    } catch {
      return .failure(error)
    }
  }
}
