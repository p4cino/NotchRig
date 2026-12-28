import Foundation

/// A ticket with everything an agent needs to work on it. All text is untrusted input.
public struct WorkItem: Hashable, Sendable {
  public struct Comment: Hashable, Sendable {
    public let author: String
    public let text: String

    public init(author: String, text: String) {
      self.author = author
      self.text = text
    }
  }

  public let key: IssueKey
  public let summary: String
  /// Markdown.
  public let details: String
  /// Markdown, or `nil` when the ticket has no separate acceptance criteria.
  public let acceptanceCriteria: String?
  /// Oldest first.
  public let comments: [Comment]

  public init(
    key: IssueKey,
    summary: String,
    details: String = "",
    acceptanceCriteria: String? = nil,
    comments: [Comment] = []
  ) {
    self.key = key
    self.summary = summary
    self.details = details
    self.acceptanceCriteria = acceptanceCriteria
    self.comments = comments
  }
}

/// How far a run goes without the user.
public enum WorkflowMode: String, CaseIterable, Codable, Sendable {
  /// Writes the OpenSpec proposal and waits for review.
  case propose
  /// Continues with the implementation.
  case proposeAndApply

  public var title: String {
    switch self {
    case .propose: "Propose"
    case .proposeAndApply: "Propose + Apply"
    }
  }
}

/// An agent CLI the user can pick.
public struct RunnerDescriptor: Identifiable, Hashable, Sendable {
  public let id: String
  public let name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// What the **Run** button asks for.
public struct WorkRequest: Hashable, Sendable {
  public let item: WorkItem
  public let mode: WorkflowMode
  public let runner: RunnerDescriptor

  public init(item: WorkItem, mode: WorkflowMode, runner: RunnerDescriptor) {
    self.item = item
    self.mode = mode
    self.runner = runner
  }
}

/// The ticket text that user-defined agents can place in their arguments. All text is untrusted.
public struct AgentTicket: Hashable, Sendable {
  public let key: IssueKey
  public let title: String
  /// Markdown. Empty when the stage that runs the agent has no ticket text, such as applying a
  /// reviewed proposal.
  public let details: String

  public init(key: IssueKey, title: String, details: String = "") {
    self.key = key
    self.title = title
    self.details = details
  }
}

/// One prompt for one agent in one directory.
public struct AgentTask: Hashable, Sendable {
  public let title: String
  public let runnerID: String
  public let prompt: String
  public let directory: URL
  /// Added to the agent's environment.
  public let environment: [String: String]
  /// What `{ticket.…}` placeholders of a user-defined agent stand for.
  public let ticket: AgentTicket?

  public init(
    title: String,
    runnerID: String,
    prompt: String,
    directory: URL,
    environment: [String: String] = [:],
    ticket: AgentTicket? = nil
  ) {
    self.title = title
    self.runnerID = runnerID
    self.prompt = prompt
    self.directory = directory
    self.environment = environment
    self.ticket = ticket
  }
}
