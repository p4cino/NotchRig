import DevHubCore
import NotchPluginSDK

/// What the UI shows about one ticket's worktree.
struct WorkspaceRecord: Identifiable, Hashable, Sendable {
  enum Phase: Hashable, Sendable {
    /// A worktree exists and nothing is going on.
    case idle
    /// Working without an agent. The text says on what.
    case preparing(String)
    case agentRunning(OpenSpecOrchestrator.Stage)
    case awaitingReview
    case done
    case failed(String)
    case cancelled
  }

  let key: IssueKey
  var phase: Phase
  /// `nil` until the worktree has been created.
  var worktree: Worktree?
  var proposal: ChangeProposal?
  /// Set when the user tried to remove a worktree that has uncommitted changes.
  var changesBlockingRemoval: Int?

  var id: IssueKey { key }

  var isBusy: Bool {
    switch phase {
    case .preparing, .agentRunning: true
    case .idle, .awaitingReview, .done, .failed, .cancelled: false
    }
  }

  var canApply: Bool { !isBusy && worktree != nil && proposal?.hasOpenTasks == true }

  var statusText: String {
    switch phase {
    case .idle: "Ready"
    case .preparing(let step): step
    case .agentRunning(.propose): "Proposing"
    case .agentRunning(.apply): "Applying"
    case .awaitingReview: "Ready for review"
    case .done: "Done"
    case .failed: "Failed"
    case .cancelled: "Cancelled"
    }
  }

  // MARK: Live Activity

  static func activityKey(for key: IssueKey) -> String { "workspace.\(key)" }

  /// `nil` while there is nothing to report, or while the agent has an activity of its own.
  var liveActivity: LiveActivity? {
    let (icon, text, priority): (String, String, LiveActivityPriority)
    switch phase {
    case .idle, .cancelled, .agentRunning: return nil
    case .preparing: (icon, text, priority) = ("arrow.triangle.branch", "Preparing", .standard)
    case .awaitingReview: (icon, text, priority) = ("doc.text", "Review", .timeSensitive)
    case .done: (icon, text, priority) = ("checkmark.circle", "Done", .timeSensitive)
    case .failed: (icon, text, priority) = ("exclamationmark.triangle", "Failed", .timeSensitive)
    }
    return LiveActivity(
      key: Self.activityKey(for: key), title: "\(key): \(statusText)", systemImage: icon,
      content: .text(text), priority: priority, relevantContexts: [.development])
  }
}

/// User settings of the plugin.
struct WorkspaceConfiguration: Hashable, Codable, Sendable {
  var mappings: [RepoMapping] = []
  /// Pushes the ticket's branch after a successful apply. Off by default.
  var pushesAfterApply = false
  /// Folders searched for `git`, `openspec` and package managers before the usual ones.
  var toolDirectories: [String] = []
  /// Runner for applying a change that an earlier session proposed.
  var lastRunnerID: String?

  init() {}

  /// Tolerates missing values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    mappings = read(.mappings, or: defaults.mappings)
    pushesAfterApply = read(.pushesAfterApply, or: defaults.pushesAfterApply)
    toolDirectories = read(.toolDirectories, or: defaults.toolDirectories)
    lastRunnerID = try? container.decodeIfPresent(String.self, forKey: .lastRunnerID)
  }

  func mapping(for key: IssueKey) -> RepoMapping? {
    mappings.first { $0.projectPrefix == key.projectPrefix }
  }
}
