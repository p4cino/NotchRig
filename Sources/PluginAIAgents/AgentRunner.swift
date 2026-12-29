import DevHubCore
import Foundation

/// Starts one kind of agent and reports what it does.
protocol AgentRunner: Sendable {
  /// Finishes after `.finished`, or throws if the agent fails. Cancelling the consuming task stops
  /// the agent.
  func events(for run: AgentRun) -> AsyncThrowingStream<AgentEvent, any Error>
}

/// Everything one execution of an agent needs.
struct AgentRun: Sendable {
  let prompt: String
  let directory: URL
  let environment: [String: String]
  /// Called when the agent asks for permission. The agent waits for the answer.
  let decide: @Sendable (ApprovalRequest) async -> ApprovalDecision

  init(
    prompt: String,
    directory: URL,
    environment: [String: String] = [:],
    decide: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision = { _ in .deny }
  ) {
    self.prompt = prompt
    self.directory = directory
    self.environment = environment
    self.decide = decide
  }
}

enum AgentEvent: Hashable, Sendable {
  case started(sessionID: String)
  case message(String)
  /// `summary` is the command, file or query, if the tool has one.
  case toolUse(name: String, summary: String)
  case approvalRequested(ApprovalRequest)
  /// The agent no longer waits for an answer.
  case approvalWithdrawn(id: String)
  case usage(TokenUsage)
  /// Something went wrong that did not end the run, or the agent wrote to its error output.
  case diagnostic(String)
  case finished(AgentResult)
}

struct ApprovalRequest: Identifiable, Hashable, Sendable {
  let id: String
  let toolName: String
  /// The tool's complete input. The user decides based on it, so it is never shortened.
  let input: JSONValue

  /// What the tool is about to do, safe to display. A command comes first and unescaped, but no
  /// other field is left out: a tool could take a target or a flag next to it.
  var details: String {
    guard
      var others = input.objectValue,
      let rawCommand = others.removeValue(forKey: "command")?.stringValue
    else {
      return input.text(isPretty: true).sanitizedForDisplay
    }
    let command = rawCommand.sanitizedForDisplay
    guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return input.text(isPretty: true).sanitizedForDisplay
    }
    let rest =
      others.isEmpty
      ? "" : "\n\n\(JSONValue.object(others).text(isPretty: true).sanitizedForDisplay)"
    return command + rest
  }
}

enum ApprovalDecision: Hashable, Sendable {
  case approve
  case deny
}

struct TokenUsage: Hashable, Sendable {
  var input = 0
  var output = 0

  init(input: Int = 0, output: Int = 0) {
    self.input = max(0, input)
    self.output = max(0, output)
  }

  /// Saturates instead of trapping on untrusted counts from a CLI.
  var total: Int { Self.saturatingAdd(input, output) }

  static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
    let (sum, overflow) = max(0, lhs).addingReportingOverflow(max(0, rhs))
    return overflow ? .max : sum
  }
}

struct AgentResult: Hashable, Sendable {
  let isSuccess: Bool
  /// The agent's final answer, or the reason it failed.
  let text: String
}

enum AgentError: UserFacingError, Hashable, Sendable {
  case unknownRunner(String)
  case missingPromptPlaceholder
  /// A runner template lets a free-text placeholder begin an option (see `ARCHITECTURE.md` §28.5).
  case invalidRunnerArguments(String)
  /// The agent reported a failure.
  case failed(String)
  /// The process ended without reporting a result.
  case endedEarly(status: Int32, message: String)
  /// A user-defined agent that cannot be run as saved.
  case invalidCustomAgent(String)
  /// A user-defined agent that uses `{ticket.…}` was started without a ticket.
  case missingTicket
  /// The user did not approve the first run of a new or edited user-defined agent.
  case notConfirmed

  var description: String {
    switch self {
    case .unknownRunner(let id): L10n.format("The runner “%@” no longer exists.", id)
    case .missingPromptPlaceholder:
      L10n.format("The runner's arguments must contain %@.", RunnerTemplate.promptPlaceholder)
    case .invalidRunnerArguments(let name):
      L10n.format(
        "The runner “%1$@” lets the prompt begin an option. Put %2$@ after a lone “--”, or attach it with “=” as in “--prompt=%3$@”.",
        name, RunnerTemplate.promptPlaceholder, RunnerTemplate.promptPlaceholder)
    case .failed(let reason):
      reason.isEmpty ? L10n.string("The agent reported a failure.") : reason
    case .endedEarly(let status, let message):
      message.isEmpty ? L10n.format("The agent stopped with status %d.", status) : message
    case .invalidCustomAgent(let reason):
      L10n.format("This agent cannot run: %@", reason)
    case .missingTicket:
      L10n.string("This agent uses ticket placeholders, but this run has no ticket.")
    case .notConfirmed:
      L10n.string("The first run of this agent was not approved.")
    }
  }
}
