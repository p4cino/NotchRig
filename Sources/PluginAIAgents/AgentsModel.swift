import DevHubCore
import Foundation
import NotchPluginSDK
import Observation

/// Runs agents, keeps their logs and collects the user's approvals.
@Observable
@MainActor
final class AgentsModel: AgentService {
  typealias MakeRunner = @MainActor (RunnerTemplate, ToolEnvironment) -> any AgentRunner
  typealias MakeCustomRunner =
    @MainActor (RenderedAgentCommand, ToolEnvironment) -> any AgentRunner
  typealias IsExecutableAvailable = @Sendable (String, ToolEnvironment) -> Bool

  static let defaultIsExecutableAvailable: IsExecutableAvailable = { executable, tools in
    (try? tools.locate(executable)) != nil
  }

  /// A user-defined agent about to run, with the command exactly as it will run.
  struct CustomRun {
    let definition: CustomAgentDefinition
    let command: RenderedAgentCommand
  }

  static let defaultCustomRunner: MakeCustomRunner = { command, tools in
    CustomAgentRunner(command: command, tools: tools, processes: ProcessRunner())
  }

  static let configurationKey = "configuration"
  static let maximumFinishedRuns = 5
  private static let maximumWithdrawnApprovals = 256

  private struct RunnerAvailability: Equatable, Sendable {
    var runners: [RunnerDescriptor] = []
    var templateIDs: Set<String> = []
    var customAgentIDs: Set<String> = []
  }

  /// Newest first.
  private(set) var runs: [AgentRunRecord] = []
  private var availability = RunnerAvailability()
  /// Configured runners whose executable is currently found on disk, in configuration order.
  var runners: [RunnerDescriptor] { availability.runners }
  var configuration: AgentsConfiguration {
    didSet {
      if configuration != oldValue {
        saveConfiguration()
        if configuration.toolDirectories != oldValue.toolDirectories
          || !configuration.templates.elementsEqual(
            oldValue.templates, by: { $0.id == $1.id && $0.executable == $1.executable })
          || !configuration.customAgents.elementsEqual(
            oldValue.customAgents, by: { $0.id == $1.id && $0.executable == $1.executable })
        {
          refreshRunners()
        } else if !configuration.templates.elementsEqual(
          oldValue.templates, by: { $0.id == $1.id && $0.name == $1.name })
          || !configuration.customAgents.elementsEqual(
            oldValue.customAgents, by: { $0.id == $1.id && $0.name == $1.name })
        {
          updateRunnerNames()
        }
      }
    }
  }

  struct ApprovalKey: Hashable, Sendable {
    let runID: AgentRunRecord.ID
    let requestID: String
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let makeRunner: MakeRunner
  @ObservationIgnored private let makeCustomRunner: MakeCustomRunner
  @ObservationIgnored private let isExecutableAvailable: IsExecutableAvailable
  @ObservationIgnored private var jobs: [AgentRunRecord.ID: Task<Void, Never>] = [:]
  /// Keyed per run so concurrent agents that reuse a request ID cannot interfere with each other.
  @ObservationIgnored private var pending:
    [ApprovalKey: CheckedContinuation<ApprovalDecision, Never>] =
      [:]
  /// Withdrawals that arrived on the event stream before `decision(on:in:)` acquired the main actor.
  @ObservationIgnored private var withdrawn: [ApprovalKey] = []

  init(
    context: PluginContext, makeRunner: @escaping MakeRunner,
    makeCustomRunner: @escaping MakeCustomRunner = AgentsModel.defaultCustomRunner,
    isExecutableAvailable: @escaping IsExecutableAvailable =
      AgentsModel.defaultIsExecutableAvailable
  ) {
    self.context = context
    self.makeRunner = makeRunner
    self.makeCustomRunner = makeCustomRunner
    self.isExecutableAvailable = isExecutableAvailable
    configuration = context.preference(forKey: Self.configurationKey) ?? AgentsConfiguration()
    refreshRunners()
  }

  /// Re-checks which configured runner executables exist on disk.
  func refreshRunners() {
    let tools = ToolEnvironment(extraDirectories: configuration.toolDirectories)
    // Reserve every template ID before checking availability so a custom agent sharing an
    // uninstalled built-in template's ID is never offered.
    var seenIDs: Set<String> = []
    var updated = RunnerAvailability()
    for template in configuration.templates {
      guard seenIDs.insert(template.id).inserted else { continue }
      if isExecutableAvailable(template.executable, tools) {
        updated.templateIDs.insert(template.id)
        updated.runners.append(RunnerDescriptor(id: template.id, name: template.name))
      }
    }
    for agent in configuration.customAgents {
      guard seenIDs.insert(agent.id).inserted else { continue }
      if CustomAgentValidator.hasValidExecutablePath(agent.executable),
        isExecutableAvailable(agent.executable, tools)
      {
        updated.customAgentIDs.insert(agent.id)
        updated.runners.append(RunnerDescriptor(id: agent.id, name: agent.name))
      }
    }
    if availability != updated { availability = updated }
  }

  /// Updates runner display names in memory without probing executables on disk.
  private func updateRunnerNames() {
    var namesByID: [String: String] = [:]
    for template in configuration.templates where availability.templateIDs.contains(template.id) {
      if namesByID[template.id] == nil {
        namesByID[template.id] = template.name
      }
    }
    for agent in configuration.customAgents where availability.customAgentIDs.contains(agent.id) {
      if namesByID[agent.id] == nil {
        namesByID[agent.id] = agent.name
      }
    }
    var updated = availability
    updated.runners = availability.runners.map { descriptor in
      RunnerDescriptor(id: descriptor.id, name: namesByID[descriptor.id] ?? descriptor.name)
    }
    if availability != updated { availability = updated }
  }

  func isAvailable(_ template: RunnerTemplate) -> Bool {
    availability.templateIDs.contains(template.id)
  }

  func isAvailable(_ definition: CustomAgentDefinition) -> Bool {
    availability.customAgentIDs.contains(definition.id)
  }

  // MARK: Runs

  func run(_ task: AgentTask) async throws {
    let tools = ToolEnvironment(extraDirectories: configuration.toolDirectories)
    if let template = configuration.templates.first(where: { $0.id == task.runnerID }) {
      try await execute(
        task, runnerName: template.name, runner: makeRunner(template, tools), custom: nil)
    } else if let definition = configuration.customAgents.first(where: { $0.id == task.runnerID }) {
      guard configuration.customAgents.filter({ $0.id == task.runnerID }).count == 1 else {
        throw AgentError.invalidCustomAgent(
          L10n.string("Two custom agents share the same identifier."))
      }
      // Everything that can be refused is refused before a run record exists or anything asks.
      let command = try CustomAgentRenderer.render(definition, for: task)
      do {
        _ = try tools.locate(command.executable)
      } catch {
        throw AgentError.invalidCustomAgent(error.userMessage)
      }
      try await execute(
        task, runnerName: definition.name.logExcerpt, runner: makeCustomRunner(command, tools),
        custom: CustomRun(definition: definition, command: command))
    } else {
      throw AgentError.unknownRunner(task.runnerID)
    }
  }

  private func execute(
    _ task: AgentTask, runnerName: String, runner: any AgentRunner, custom: CustomRun?
  ) async throws {
    let record = AgentRunRecord(title: task.title, runnerName: runnerName)
    let id = record.id
    let agentRun = makeRun(id, for: task)
    runs.insert(record, at: 0)
    refresh(id)

    // Owned by this plugin's context, so disabling the plugin stops the agent no matter who
    // asked for it.
    var failure: (any Error)? = CancellationError()
    let job = context.run { [weak self] in
      do {
        if let custom {
          // Not `self?`: a model that is gone must end the run, never skip the question.
          guard let self else { throw CancellationError() }
          try await confirmFirstRun(of: custom, in: id)
        }
        for try await event in runner.events(for: agentRun) {
          self?.apply(event, to: id)
        }
        try Task.checkCancellation()
        failure = nil
      } catch {
        failure = Task.isCancelled ? CancellationError() : error
      }
    }
    jobs[id] = job
    await withTaskCancellationHandler {
      await job.value
    } onCancel: {
      job.cancel()
    }
    jobs[id] = nil
    finish(id, failure)
    if let failure { throw failure }
  }

  /// A new or edited user-defined agent runs only after the user has seen the exact command and
  /// approved it, here in the notch like any other approval. The approval holds for this
  /// definition until it changes.
  private func confirmFirstRun(of custom: CustomRun, in id: AgentRunRecord.ID) async throws {
    guard !configuration.isConfirmed(custom.definition) else { return }
    let request = ApprovalRequest(
      id: "first-run",
      toolName: L10n.format("Run Custom Agent “%@”", custom.definition.name.logExcerpt),
      input: [
        "command":
          .string(
            L10n.format(
              "First run of “%1$@”, new or edited. It will start this program with exactly the arguments below, placeholders already filled in. Approve only if you trust it.\n\n%2$@",
              custom.definition.name.logExcerpt,
              custom.command.displayText
            ))
      ])
    let decision = await decision(on: request, in: id)
    try Task.checkCancellation()
    guard decision == .approve else { throw AgentError.notConfirmed }
    // Deleted while the question was open: there is nothing left to approve.
    guard configuration.customAgents.contains(where: { $0.id == custom.definition.id }) else {
      throw CancellationError()
    }
    configuration.confirm(custom.definition)
  }

  func cancel(_ id: AgentRunRecord.ID) {
    jobs[id]?.cancel()
  }

  /// Removes a finished run from the list.
  func dismiss(_ id: AgentRunRecord.ID) {
    runs.removeAll { $0.id == id && !$0.isRunning }
  }

  private func apply(_ event: AgentEvent, to id: AgentRunRecord.ID) {
    if case .approvalWithdrawn(let requestID) = event {
      let key = ApprovalKey(runID: id, requestID: requestID)
      if pending[key] != nil {
        resolve(key, .deny)
      } else if !withdrawn.contains(key) {
        if withdrawn.count >= Self.maximumWithdrawnApprovals {
          withdrawn.removeFirst()
        }
        withdrawn.append(key)
      }
    }
    update(id) { $0.apply(event) }
  }

  private func finish(_ id: AgentRunRecord.ID, _ failure: (any Error)?) {
    withdrawn.removeAll { $0.runID == id }
    for key in pending.keys where key.runID == id {
      pending.removeValue(forKey: key)?.resume(returning: .deny)
    }
    update(id) {
      $0.approvals = []
      $0.status =
        switch failure {
        case nil: .succeeded
        case is CancellationError: .cancelled
        case let error?: .failed(error.userMessage)
        }
    }
    let finished = runs.filter { !$0.isRunning }.dropFirst(Self.maximumFinishedRuns)
    runs.removeAll { finished.map(\.id).contains($0.id) }
  }

  private func update(_ id: AgentRunRecord.ID, _ change: (inout AgentRunRecord) -> Void) {
    guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
    change(&runs[index])
    refresh(id)
  }

  /// Brings the Live Activity and the commands in line with the run.
  private func refresh(_ id: AgentRunRecord.ID) {
    guard let run = runs.first(where: { $0.id == id }) else { return }
    if run.isRunning {
      context.publish(run.liveActivity)
    } else {
      context.endActivity(key: run.activityKey)
    }
    refreshCommands()
  }

  // MARK: Approvals

  /// The request that has waited longest, and its run.
  var nextApproval: (run: AgentRunRecord, request: ApprovalRequest)? {
    runs.reversed().lazy.compactMap { run in run.approvals.first.map { (run, $0) } }.first
  }

  func resolve(_ key: ApprovalKey, _ decision: ApprovalDecision) {
    guard let continuation = pending.removeValue(forKey: key) else { return }
    update(key.runID) { $0.approvals.removeAll { $0.id == key.requestID } }
    continuation.resume(returning: decision)
  }

  private func makeRun(_ id: AgentRunRecord.ID, for task: AgentTask) -> AgentRun {
    AgentRun(
      prompt: task.prompt, directory: task.directory, environment: task.environment
    ) { [weak self] request in
      await self?.decision(on: request, in: id) ?? .deny
    }
  }

  /// Suspends until the user decides. Ends with a refusal when the run is cancelled.
  private func decision(
    on request: ApprovalRequest, in id: AgentRunRecord.ID
  ) async -> ApprovalDecision {
    let key = ApprovalKey(runID: id, requestID: request.id)
    if let index = withdrawn.firstIndex(of: key) {
      withdrawn.remove(at: index)
      return .deny
    }
    // A repeated ID in the same run would strand the first continuation.
    guard runs.first(where: { $0.id == id })?.isRunning == true, pending[key] == nil else {
      return .deny
    }
    return await withTaskCancellationHandler {
      if Task.isCancelled { return .deny }
      return await withCheckedContinuation { continuation in
        pending[key] = continuation
        update(id) { $0.approvals.append(request) }
      }
    } onCancel: {
      Task { @MainActor in self.resolve(key, .deny) }
    }
  }

  // MARK: Commands

  private func refreshCommands() {
    var commands = runs.filter(\.isRunning).map { run in
      PluginCommand(
        key: "stop.\(run.id)", title: L10n.format("Stop Agent: %@", run.title),
        keywords: ["cancel", run.runnerName], systemImage: "stop"
      ) { [weak self] in self?.cancel(run.id) }
    }
    if let (run, request) = nextApproval {
      let key = ApprovalKey(runID: run.id, requestID: request.id)
      commands += [
        PluginCommand(
          key: "approve", title: L10n.format("Approve %@", request.toolName.logExcerpt),
          keywords: ["agent", "allow"], systemImage: "checkmark"
        ) { [weak self] in self?.resolve(key, .approve) },
        PluginCommand(
          key: "deny", title: L10n.format("Deny %@", request.toolName.logExcerpt),
          keywords: ["agent", "refuse"],
          systemImage: "xmark"
        ) { [weak self] in self?.resolve(key, .deny) },
      ]
    }
    context.setCommands(commands)
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("AgentsConfiguration must always be encodable: \(error)")
    }
  }
}
