import DevHubCore
import Foundation
import NotchPluginSDK
import Observation

/// Takes a ticket from worktree to OpenSpec proposal to implementation.
@Observable
@MainActor
final class WorkspaceModel: WorkspaceService {
  typealias Stage = OpenSpecOrchestrator.Stage

  static let configurationKey = "configuration"

  enum ProjectFocusTarget: Equatable, Sendable {
    case existing(UUID)
    case draft(projectPrefix: String)
  }

  struct ProjectFocusRequest: Equatable, Sendable {
    let id: UUID
    let target: ProjectFocusTarget
  }

  /// Tickets with a worktree or a run, sorted by key.
  private(set) var records: [WorkspaceRecord] = []
  /// Problem that concerns no single ticket, such as a repository that moved.
  private(set) var notice: String?
  /// One-shot request asking Settings to focus an existing mapping or open a new draft editor.
  private(set) var projectFocusRequest: ProjectFocusRequest?
  var configuration: WorkspaceConfiguration {
    didSet {
      if configuration != oldValue {
        saveConfiguration()
      }
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let hub: DevHub
  @ObservationIgnored private let processes: any ProcessRunning
  @ObservationIgnored private let baseTools: ToolEnvironment?
  @ObservationIgnored private var jobs: [IssueKey: Task<Void, Never>] = [:]
  @ObservationIgnored private var refreshTask: Task<Void, Never>?

  /// - Parameter tools: Replaces the tool lookup in tests.
  init(
    context: PluginContext, hub: DevHub, processes: any ProcessRunning,
    tools: ToolEnvironment? = nil
  ) {
    self.context = context
    self.hub = hub
    self.processes = processes
    baseTools = tools
    configuration = context.preference(forKey: Self.configurationKey) ?? WorkspaceConfiguration()
  }

  // MARK: WorkspaceService

  func obstacle(to key: IssueKey) -> WorkspaceObstacle? {
    guard let mapping = configuration.mapping(for: key) else {
      return WorkspaceObstacle(
        message: L10n.format(
          "Connect %@ to a repository in Settings › Plugins.", key.projectPrefix),
        kind: .workspaceConfiguration(projectPrefix: key.projectPrefix)
      )
    }
    do {
      _ = try mapping.validated()
    } catch {
      return WorkspaceObstacle(
        message: error.description,
        kind: .workspaceConfiguration(projectPrefix: key.projectPrefix)
      )
    }
    guard let agents = hub.agents else {
      return WorkspaceObstacle(
        message: L10n.string("Turn on AI Agents in Settings › Plugins."),
        kind: .agentsConfiguration
      )
    }
    guard !agents.runners.isEmpty else {
      return WorkspaceObstacle(
        message: L10n.string("No installed AI agent CLI found."),
        kind: .agentsConfiguration
      )
    }
    if let record = record(for: key), record.isBusy {
      return WorkspaceObstacle(
        message: L10n.format("%@ is already running.", key.description),
        kind: .busy
      )
    }
    // Two Git commands that update the same refs at once would fail.
    return isPreparing
      ? WorkspaceObstacle(
        message: L10n.string("Another worktree is being prepared."),
        kind: .busy
      )
      : nil
  }

  func focusProjectConfiguration(for projectPrefix: String) {
    let trimmed = projectPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if let existing = configuration.mappings.first(where: {
      $0.projectPrefix.caseInsensitiveCompare(trimmed) == .orderedSame
    }) {
      projectFocusRequest = ProjectFocusRequest(id: UUID(), target: .existing(existing.id))
    } else {
      projectFocusRequest = ProjectFocusRequest(id: UUID(), target: .draft(projectPrefix: trimmed))
    }
  }

  func consumeProjectFocusRequest(_ requestID: UUID) {
    guard projectFocusRequest?.id == requestID else { return }
    projectFocusRequest = nil
  }

  func addMapping(_ mapping: RepoMapping) {
    configuration.mappings.append(mapping)
  }

  func status(of key: IssueKey) -> String? {
    record(for: key)?.statusText
  }

  func start(_ request: WorkRequest) {
    let key = request.item.key
    guard obstacle(to: key) == nil,
      let mapping = try? configuration.mapping(for: key)?.validated()
    else { return }
    configuration.lastRunnerID = request.runner.id
    launch(key, phase: .preparing(L10n.string("Creating worktree"))) { model in
      let worktree = try await model.prepareWorktree(for: request.item, in: mapping)
      for stage in OpenSpecOrchestrator.stages(for: request.mode) {
        try await model.run(stage, for: request.item, in: worktree, runner: request.runner.id)
      }
      // Not between the stages: the ticket must stay busy until the last one is over.
      model.update(key) { $0.phase = request.mode == .propose ? .awaitingReview : .done }
    }
  }

  // MARK: Actions

  /// Implements the change the user has reviewed.
  func apply(_ key: IssueKey) {
    guard let record = record(for: key), record.canApply, let worktree = record.worktree,
      let runner = applyRunner
    else { return }
    launch(key, phase: .agentRunning(.apply)) { model in
      try await model.run(.apply, for: nil, in: worktree, runner: runner.id)
      model.update(key) { $0.phase = .done }
    }
  }

  /// The runner used last, or the first one while that one is unavailable.
  var applyRunner: RunnerDescriptor? {
    let runners = hub.agents?.runners ?? []
    return runners.first { $0.id == configuration.lastRunnerID } ?? runners.first
  }

  var applyUnavailableReason: String {
    hub.agents == nil
      ? L10n.string("AI Agents is off")
      : L10n.string("No installed AI agent CLI found.")
  }

  func cancel(_ key: IssueKey) {
    jobs[key]?.cancel()
  }

  /// Lists existing worktrees. Runs when the tab appears, never in the background.
  func refresh() {
    hub.agents?.refreshRunners()
    refreshTask?.cancel()
    refreshTask = context.run { [weak self] in await self?.loadWorktrees() }
  }

  /// Removes the worktree and keeps its branch. With uncommitted changes, the first call only
  /// asks for confirmation.
  func remove(_ key: IssueKey, discardingChanges: Bool = false) {
    guard let record = record(for: key), !record.isBusy, !isPreparing,
      let worktree = record.worktree,
      let mapping = try? configuration.mapping(for: key)?.validated()
    else { return }
    let previous = record.phase
    launch(key, phase: .preparing(L10n.string("Removing worktree"))) { model in
      do {
        try await model.git.remove(
          worktree, from: mapping, discardingChanges: discardingChanges)
        model.records.removeAll { $0.key == key }
        model.refreshCommands()
        // Also replaces a refresh that may have seen the worktree before it was removed.
        model.refresh()
      } catch WorktreeError.uncommittedChanges(let count) {
        model.update(key) {
          $0.phase = previous
          $0.changesBlockingRemoval = count
        }
      }
    }
  }

  func keepWorktree(_ key: IssueKey) {
    update(key) { $0.changesBlockingRemoval = nil }
  }

  /// Hides a run that failed before it had a worktree.
  func dismiss(_ key: IssueKey) {
    guard let record = record(for: key), !record.isBusy, record.worktree == nil else { return }
    context.endActivity(key: WorkspaceRecord.activityKey(for: key))
    records.removeAll { $0.key == key }
  }

  /// Ends the notices about finished work once the user has seen them.
  func acknowledgeResults() {
    for record in records where !record.isBusy {
      context.endActivity(key: WorkspaceRecord.activityKey(for: record.key))
    }
  }

  // MARK: Workflow

  private var tools: ToolEnvironment {
    baseTools ?? ToolEnvironment(extraDirectories: configuration.toolDirectories)
  }

  private var git: GitWorktreeManager { GitWorktreeManager(tools: tools, processes: processes) }

  private var openSpec: OpenSpecOrchestrator {
    OpenSpecOrchestrator(tools: tools, processes: processes)
  }

  private var isPreparing: Bool {
    records.contains { if case .preparing = $0.phase { true } else { false } }
  }

  /// Clears the job slot and the activity for a ticket. Runs even when the task body was skipped.
  private func finishJob(_ key: IssueKey) {
    jobs[key] = nil
    if record(for: key) == nil {
      context.endActivity(key: WorkspaceRecord.activityKey(for: key))
    }
  }

  /// Runs `work` for one ticket and records how it ended.
  private func launch(
    _ key: IssueKey, phase: WorkspaceRecord.Phase,
    _ work: @escaping @MainActor (WorkspaceModel) async throws -> Void
  ) {
    if record(for: key) == nil {
      records.append(WorkspaceRecord(key: key, phase: phase))
      records.sort { $0.key.sortKey < $1.key.sortKey }
    }
    update(key) {
      $0.phase = phase
      $0.changesBlockingRemoval = nil
    }
    jobs[key] = context.run { [weak self] in
      // `PluginContext.run` skips its body when the task was cancelled before it started, and the
      // job record is cleared only here. A cancel that lands between `launch` returning and the body
      // getting a main-actor slot therefore left the ticket busy for good: `obstacle(to:)` kept
      // answering "already running", and neither Dismiss, Remove nor Refresh could clear it.
      defer { self?.finishJob(key) }
      guard let self else { return }
      do {
        try await work(self)
        try Task.checkCancellation()
      } catch {
        let isCancelled = Task.isCancelled || error is CancellationError
        update(key) { $0.phase = isCancelled ? .cancelled : .failed(error.userMessage) }
      }
    }
  }

  private func prepareWorktree(
    for item: WorkItem, in mapping: ValidatedRepoMapping
  ) async throws -> Worktree {
    let worktree = try await git.prepare(item.key, summary: item.summary, in: mapping)
    update(item.key) {
      $0.worktree = worktree
      $0.phase = .preparing(L10n.string("Setting up files"))
    }
    try await WorktreeSetup(git: git).run(in: worktree, mapping: mapping)
    update(item.key) { $0.phase = .preparing(L10n.string("Setting up OpenSpec")) }
    try await openSpec.initialize(in: worktree)
    return worktree
  }

  /// - Parameter item: Needed only for proposing.
  private func run(
    _ stage: Stage, for item: WorkItem?, in worktree: Worktree, runner: String
  ) async throws {
    guard let agents = hub.agents else { throw WorkspaceError.agentsUnavailable }
    let key = worktree.key
    let isPushing = configuration.pushesAfterApply
    let change = OpenSpecOrchestrator.changeName(for: worktree)
    let prompt: String
    switch (stage, item) {
    case (.propose, let item?):
      prompt = OpenSpecPrompt.propose(item, change: change)
    case (.propose, nil):
      return
    case (.apply, _):
      guard let proposal = try await openSpec.proposal(in: worktree) else {
        throw OpenSpecError.missingProposal(change)
      }
      prompt = OpenSpecPrompt.apply(change: proposal.name, shouldCommit: isPushing)
    }

    update(key) { $0.phase = .agentRunning(stage) }
    try await agents.run(
      AgentTask(
        title: key.description, runnerID: runner, prompt: prompt, directory: worktree.directory,
        environment: PushGuard.environment,
        ticket: AgentTicket(key: key, title: item?.summary ?? "", details: item?.details ?? "")))
    let proposal = try await openSpec.proposal(in: worktree)
    if stage == .propose, proposal == nil { throw OpenSpecError.missingProposal(change) }
    update(key) { $0.proposal = proposal }
    if stage == .apply, isPushing, configuration.pushesAfterApply {
      update(key) { $0.phase = .preparing(L10n.string("Pushing")) }
      try await git.push(worktree)
    }
  }

  private func loadWorktrees() async {
    let (git, openSpec) = (git, openSpec)
    var found: [WorkspaceRecord] = []
    var seenKeys: Set<IssueKey> = []
    var problem: String?
    for mapping in configuration.mappings {
      guard !Task.isCancelled else { return }
      do {
        let mapping = try mapping.validated()
        for worktree in try await git.worktrees(in: mapping)
        where seenKeys.insert(worktree.key).inserted {
          let proposal = try await openSpec.proposal(in: worktree)
          found.append(
            WorkspaceRecord(
              key: worktree.key,
              phase: proposal?.hasOpenTasks == true ? .awaitingReview : .idle,
              worktree: worktree, proposal: proposal))
        }
      } catch {
        guard !Task.isCancelled else { return }
        problem = "\(mapping.projectPrefix): \(error.userMessage)"
      }
    }
    guard !Task.isCancelled else { return }
    notice = problem
    // How a run of this session ended is not visible on disk.
    let known = records.filter {
      $0.isBusy || $0.isFailed || $0.phase == .done || $0.changesBlockingRemoval != nil
    }
    for record in known {
      if let index = found.firstIndex(where: { $0.key == record.key }) {
        if record.isBusy || record.isFailed || record.phase == .done {
          found[index].phase = record.phase
        }
        if record.isBusy || record.phase == .done {
          found[index].proposal = record.proposal ?? found[index].proposal
        }
        found[index].changesBlockingRemoval = record.changesBlockingRemoval
      } else if record.isBusy || record.isFailed {
        found.append(record)
      }
    }
    records = found.sorted { $0.key.sortKey < $1.key.sortKey }
    refreshCommands()
  }

  private func record(for key: IssueKey) -> WorkspaceRecord? {
    records.first { $0.key == key }
  }

  private func update(_ key: IssueKey, _ change: (inout WorkspaceRecord) -> Void) {
    guard let index = records.firstIndex(where: { $0.key == key }) else { return }
    change(&records[index])
    if let activity = records[index].liveActivity {
      context.publish(activity)
    } else {
      context.endActivity(key: WorkspaceRecord.activityKey(for: key))
    }
    refreshCommands()
  }

  private func refreshCommands() {
    var commands: [PluginCommand] = []
    for record in records {
      let key = record.key
      if record.isBusy {
        commands.append(
          PluginCommand(
            key: "cancel.\(key)", title: L10n.format("Cancel %@", key.description),
            keywords: ["stop", "worktree"],
            systemImage: "stop"
          ) { [weak self] in self?.cancel(key) })
      } else if record.phase == .awaitingReview, record.canApply {
        commands.append(
          PluginCommand(
            key: "apply.\(key)", title: L10n.format("Apply %@", key.description),
            keywords: ["openspec", "implement"],
            systemImage: "hammer"
          ) { [weak self] in self?.apply(key) })
      }
    }
    context.setCommands(commands)
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("WorkspaceConfiguration must always be encodable: \(error)")
    }
  }
}

enum WorkspaceError: UserFacingError, Hashable, Sendable {
  case agentsUnavailable

  var description: String { L10n.string("Turn on AI Agents in Settings › Plugins.") }
}

extension WorkspaceRecord {
  var isFailed: Bool {
    if case .failed = phase { true } else { false }
  }
}

extension IssueKey {
  /// Orders `APP-9` before `APP-10`.
  fileprivate var sortKey: (String, Int, String) { (projectPrefix, number.count, number) }
}
