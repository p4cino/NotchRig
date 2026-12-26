import Observation

/// Prepares worktrees and drives the OpenSpec workflow. Provided by `PluginWorktreeOpenSpec`.
@MainActor
public protocol WorkspaceService: AnyObject {
  /// Why work on this ticket cannot start now, in words for the user, or `nil` if it can.
  func obstacle(to key: IssueKey) -> String?

  /// Short status of the ticket's current run, or `nil` if there is none.
  func status(of key: IssueKey) -> String?

  /// Starts in the background. Does nothing while `obstacle(to:)` reports a problem.
  func start(_ request: WorkRequest)
}

/// Runs agent CLIs. Provided by `PluginAIAgents`.
@MainActor
public protocol AgentService: AnyObject {
  var runners: [RunnerDescriptor] { get }

  /// Returns when the agent has finished successfully. Cancelling the surrounding task stops the
  /// agent.
  func run(_ task: AgentTask) async throws
}

/// Where the Dev Hub plugins find each other.
///
/// The plugins never import one another, and each one can be disabled on its own. A plugin
/// connects its service in `start()` and disconnects it in `stop()`, so a service is present
/// exactly while its plugin is active. The object does nothing by itself.
@Observable
@MainActor
public final class DevHub {
  public private(set) var workspaces: (any WorkspaceService)?
  public private(set) var agents: (any AgentService)?

  public init() {}

  public func connect(workspaces: any WorkspaceService) {
    self.workspaces = workspaces
  }

  public func connect(agents: any AgentService) {
    self.agents = agents
  }

  public func disconnectWorkspaces() {
    workspaces = nil
  }

  public func disconnectAgents() {
    agents = nil
  }
}
