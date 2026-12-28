import DevHubCore
import Foundation

/// How to start an agent CLI and read its output. Editable in Settings, so a new agent that speaks
/// one of the known formats needs no code.
struct RunnerTemplate: Identifiable, Hashable, Codable, Sendable {
  /// Which JSON-lines event schema the CLI writes.
  enum Format: String, CaseIterable, Codable, Sendable {
    case claudeCode
    case cursor
    case antigravity
    case codex

    var title: String {
      switch self {
      case .claudeCode: "Claude Code"
      case .cursor: "Cursor"
      case .antigravity: "Antigravity"
      case .codex: "Codex CLI"
      }
    }
  }

  /// How the prompt reaches the CLI.
  enum PromptDelivery: String, CaseIterable, Codable, Sendable {
    /// Replaces `{prompt}` in the arguments.
    case argument
    /// Claude Code's two-way protocol: the prompt and the **Approve / Deny** answers are JSON
    /// lines on standard input.
    case claudeControlProtocol

    var title: String {
      switch self {
      case .argument: "Argument"
      case .claudeControlProtocol: "Standard input, with Approve / Deny"
      }
    }
  }

  static let promptPlaceholder = "{prompt}"
  static let directoryPlaceholder = "{directory}"

  let id: String
  var name: String
  /// A name to look up, such as `claude`, or an absolute path.
  var executable: String
  /// One element per argument. Never split, quoted or evaluated by a shell. Empty elements, which
  /// a blank line in Settings produces, are ignored.
  var arguments: [String]
  var format: Format
  var promptDelivery: PromptDelivery

  /// Substitutes placeholders inside single arguments. A prompt can contain spaces, quotes or
  /// `$(…)` and still stays exactly one argument.
  func resolvedArguments(prompt: String, directory: URL) throws(AgentError) -> [String] {
    let path = directory.path(percentEncoded: false)
    if promptDelivery == .argument, !arguments.contains(where: Self.containsPrompt) {
      throw .missingPromptPlaceholder
    }
    return arguments.filter { !$0.isEmpty }.map { Self.fill($0, prompt: prompt, directory: path) }
  }

  private static func containsPrompt(_ argument: String) -> Bool {
    argument.contains(promptPlaceholder)
  }

  /// A single pass, so placeholders that occur in the prompt itself are left alone.
  private static func fill(_ argument: String, prompt: String, directory: String) -> String {
    var result = ""
    var rest = argument[...]
    while let brace = rest.firstIndex(of: "{") {
      result += rest[..<brace]
      rest = rest[brace...]
      if rest.hasPrefix(promptPlaceholder) {
        result += prompt
        rest = rest.dropFirst(promptPlaceholder.count)
      } else if rest.hasPrefix(directoryPlaceholder) {
        result += directory
        rest = rest.dropFirst(directoryPlaceholder.count)
      } else {
        result.append(rest.removeFirst())
      }
    }
    return result + rest
  }
}

extension RunnerTemplate {
  static let builtIn: [RunnerTemplate] = [claudeCode, cursor, antigravity, codex]

  /// `--verbose` is mandatory for `stream-json` in print mode. Edits inside the worktree are
  /// accepted; other actions, such as commands, are sent to the notch for approval.
  static let claudeCode = RunnerTemplate(
    id: "claude",
    name: "Claude Code",
    executable: "claude",
    arguments: [
      "-p", "--output-format", "stream-json", "--verbose",
      "--input-format", "stream-json", "--permission-prompt-tool", "stdio",
      "--permission-mode", "acceptEdits",
    ],
    format: .claudeCode,
    promptDelivery: .claudeControlProtocol
  )

  static let cursor = RunnerTemplate(
    id: "cursor",
    name: "Cursor CLI",
    executable: "agent",
    arguments: ["-p", "--force", "--output-format", "stream-json", "--", promptPlaceholder],
    format: .cursor,
    promptDelivery: .argument
  )

  /// `-p` takes the prompt as its value, so `agy -p --mode auto …` would use `--mode` as the
  /// prompt. The attached form also keeps a prompt from being read as an option.
  static let antigravity = RunnerTemplate(
    id: "antigravity",
    name: "Antigravity CLI",
    executable: "agy",
    arguments: ["--mode", "auto", "--output-format", "stream-json", "-p=\(promptPlaceholder)"],
    format: .antigravity,
    promptDelivery: .argument
  )

  /// Codex has no `--output-format stream-json`; `exec --json` writes JSON lines instead.
  /// `--` keeps a prompt starting with `-` from being parsed as an option.
  static let codex = RunnerTemplate(
    id: "codex",
    name: "Codex CLI",
    executable: "codex",
    arguments: ["exec", "--json", "--", promptPlaceholder],
    format: .codex,
    promptDelivery: .argument
  )
}

/// User settings of the plugin.
struct AgentsConfiguration: Hashable, Codable, Sendable {
  var templates = RunnerTemplate.builtIn
  /// Folders searched for the CLIs before the usual ones.
  var toolDirectories: [String] = []
  /// Agents the user defined, with no output format of their own (see `CustomAgentDefinition`).
  var customAgents: [CustomAgentDefinition] = []
  /// Definition `id` → the `signature` the user approved. A definition that was added or edited
  /// since asks again before its next run.
  var confirmedCustomAgents: [String: String] = [:]

  init() {}

  /// Built-in templates absent by both `id` and `format` (for example, Codex after upgrading).
  var missingBuiltInTemplates: [RunnerTemplate] {
    RunnerTemplate.builtIn.filter { builtIn in
      !templates.contains { $0.id == builtIn.id || $0.format == builtIn.format }
    }
  }

  /// Appends missing built-in templates without modifying or reordering existing ones.
  mutating func addMissingBuiltInTemplates() {
    templates.append(contentsOf: missingBuiltInTemplates)
  }

  /// Tolerates missing values, and drops only those templates that cannot be read.
  /// Existing template lists are preserved as stored so user edits and deletions stay intact.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let stored = try? container.decodeIfPresent([Lossy<RunnerTemplate>].self, forKey: .templates)
    templates = stored?.compactMap(\.value) ?? RunnerTemplate.builtIn
    toolDirectories =
      (try? container.decodeIfPresent([String].self, forKey: .toolDirectories)) ?? []
    let custom = try? container.decodeIfPresent(
      [Lossy<CustomAgentDefinition>].self, forKey: .customAgents)
    customAgents = custom?.compactMap(\.value) ?? []
    confirmedCustomAgents =
      (try? container.decodeIfPresent([String: String].self, forKey: .confirmedCustomAgents)) ?? [:]
  }

  // MARK: Custom agents

  /// Identifiers a custom agent must not take: those of the built-in kind and of the others.
  func reservedIDs(excluding id: String? = nil) -> Set<String> {
    Set(templates.map(\.id) + customAgents.map(\.id).filter { $0 != id })
  }

  func isConfirmed(_ definition: CustomAgentDefinition) -> Bool {
    confirmedCustomAgents[definition.id] == definition.signature
  }

  mutating func confirm(_ definition: CustomAgentDefinition) {
    confirmedCustomAgents[definition.id] = definition.signature
  }

  /// Adds or replaces a definition, but only a valid one. A changed program, argument list or
  /// environment drops the earlier approval.
  /// - Returns: What is wrong; empty when it was saved.
  @discardableResult
  mutating func saveCustomAgent(_ definition: CustomAgentDefinition) -> [CustomAgentIssue] {
    let issues = CustomAgentValidator.issues(
      in: definition, reservedIDs: reservedIDs(excluding: definition.id))
    guard issues.isEmpty else { return issues }
    if let index = customAgents.firstIndex(where: { $0.id == definition.id }) {
      if customAgents[index].signature != definition.signature {
        confirmedCustomAgents[definition.id] = nil
      }
      customAgents[index] = definition
    } else {
      // Never inherits an approval left behind under the same identifier.
      confirmedCustomAgents[definition.id] = nil
      customAgents.append(definition)
    }
    return []
  }

  mutating func removeCustomAgent(id: String) {
    customAgents.removeAll { $0.id == id }
    confirmedCustomAgents[id] = nil
  }
}

private struct Lossy<Value: Decodable>: Decodable {
  let value: Value?

  init(from decoder: any Decoder) throws {
    value = try? Value(from: decoder)
  }
}
