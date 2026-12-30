import Foundation
import Observation

/// Canonical plugin identifiers for the Dev Hub plugins.
public enum DevHubPluginIDs {
  public static let jira = "dev.notchhub.jira"
  public static let worktreeOpenSpec = "dev.notchhub.worktree-openspec"
  public static let aiAgents = "dev.notchhub.ai-agents"
}

/// Why a workspace run cannot start right now.
public enum WorkspaceObstacleKind: Equatable, Sendable {
  case workspaceConfiguration(projectPrefix: String)
  case agentsConfiguration
  case busy
}

/// User-facing explanation paired with the kind of obstacle blocking a workspace run.
public struct WorkspaceObstacle: Equatable, Sendable {
  public let message: String
  public let kind: WorkspaceObstacleKind

  public init(message: String, kind: WorkspaceObstacleKind) {
    self.message = message
    self.kind = kind
  }
}

/// Prepares worktrees and drives the OpenSpec workflow. Provided by `PluginWorktreeOpenSpec`.
@MainActor
public protocol WorkspaceService: AnyObject {
  /// Why work on this ticket cannot start now, or `nil` if it can.
  func obstacle(to key: IssueKey) -> WorkspaceObstacle?

  /// Focuses or opens a draft editor for `projectPrefix` in Settings.
  func focusProjectConfiguration(for projectPrefix: String)

  /// Short status of the ticket's current run, or `nil` if there is none.
  func status(of key: IssueKey) -> String?

  /// Starts in the background. Does nothing while `obstacle(to:)` reports a problem.
  func start(_ request: WorkRequest)
}

@MainActor
extension WorkspaceService {
  public func focusProjectConfiguration(for projectPrefix: String) {}
}

/// Runs agent CLIs. Provided by `PluginAIAgents`.
@MainActor
public protocol AgentService: AnyObject {
  /// Configured runners whose CLI executable is currently available on disk.
  var runners: [RunnerDescriptor] { get }

  /// Re-checks which configured runner executables are available on disk.
  func refreshRunners()

  /// Returns when the agent has finished successfully. Cancelling the surrounding task stops the
  /// agent.
  func run(_ task: AgentTask) async throws
}

extension AgentService {
  public func refreshRunners() {}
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
  @ObservationIgnored private var pendingWorkspaceProjectPrefix: String?

  public init() {}

  public func connect(workspaces: any WorkspaceService) {
    self.workspaces = workspaces
    if let prefix = pendingWorkspaceProjectPrefix {
      pendingWorkspaceProjectPrefix = nil
      workspaces.focusProjectConfiguration(for: prefix)
    }
  }

  public func connect(agents: any AgentService) {
    self.agents = agents
  }

  public func disconnectWorkspaces() {
    workspaces = nil
    pendingWorkspaceProjectPrefix = nil
  }

  public func disconnectAgents() {
    agents = nil
  }

  /// Focuses or opens a draft editor for `projectPrefix` in Settings, deferring until a
  /// workspace service connects if none is currently active.
  public func focusWorkspaceProject(_ projectPrefix: String) {
    let trimmed = projectPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if let workspaces {
      workspaces.focusProjectConfiguration(for: trimmed)
    } else {
      pendingWorkspaceProjectPrefix = trimmed
    }
  }

  /// Discards any deferred workspace focus request.
  public func clearPendingWorkspaceFocus() {
    pendingWorkspaceProjectPrefix = nil
  }
}
