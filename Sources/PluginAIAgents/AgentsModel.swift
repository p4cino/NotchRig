import DevHubCore
import Foundation
import NotchPluginSDK
import Observation

/// Runs agents, keeps their logs and collects the user's approvals.
@Observable
@MainActor
final class AgentsModel: AgentService {
  typealias MakeRunner = @MainActor (RunnerTemplate, ToolEnvironment) -> any AgentRunner

  static let configurationKey = "configuration"
  static let maximumFinishedRuns = 5
  private static let maximumWithdrawnApprovals = 256

  /// Newest first.
  private(set) var runs: [AgentRunRecord] = []
  var configuration: AgentsConfiguration {
    didSet {
      if configuration != oldValue {
        saveConfiguration()
      }
    }
  }

  struct ApprovalKey: Hashable, Sendable {
    let runID: AgentRunRecord.ID
    let requestID: String
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let makeRunner: MakeRunner
  @ObservationIgnored private var jobs: [AgentRunRecord.ID: Task<Void, Never>] = [:]
  /// Keyed per run so concurrent agents that reuse a request ID cannot interfere with each other.
  @ObservationIgnored private var pending:
    [ApprovalKey: CheckedContinuation<ApprovalDecision, Never>] =
      [:]
  /// Withdrawals that arrived on the event stream before `decision(on:in:)` acquired the main actor.
  @ObservationIgnored private var withdrawn: [ApprovalKey] = []

  init(context: PluginContext, makeRunner: @escaping MakeRunner) {
    self.context = context
    self.makeRunner = makeRunner
    configuration = context.preference(forKey: Self.configurationKey) ?? AgentsConfiguration()
  }

  var runners: [RunnerDescriptor] {
    configuration.templates.map { RunnerDescriptor(id: $0.id, name: $0.name) }
  }

  // MARK: Runs

  func run(_ task: AgentTask) async throws {
    guard let template = configuration.templates.first(where: { $0.id == task.runnerID }) else {
      throw AgentError.unknownRunner(task.runnerID)
    }
    let record = AgentRunRecord(title: task.title, runnerName: template.name)
    let id = record.id
    let tools = ToolEnvironment(extraDirectories: configuration.toolDirectories)
    let runner = makeRunner(template, tools)
    let agentRun = makeRun(id, for: task)
    runs.insert(record, at: 0)
    refresh(id)

    // Owned by this plugin's context, so disabling the plugin stops the agent no matter who
    // asked for it.
    var failure: (any Error)? = CancellationError()
    let job = context.run { [weak self] in
      do {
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
        key: "stop.\(run.id)", title: "Stop Agent: \(run.title)",
        keywords: ["cancel", run.runnerName], systemImage: "stop"
      ) { [weak self] in self?.cancel(run.id) }
    }
    if let (run, request) = nextApproval {
      let key = ApprovalKey(runID: run.id, requestID: request.id)
      commands += [
        PluginCommand(
          key: "approve", title: "Approve \(request.toolName.logExcerpt)",
          keywords: ["agent", "allow"], systemImage: "checkmark"
        ) { [weak self] in self?.resolve(key, .approve) },
        PluginCommand(
          key: "deny", title: "Deny \(request.toolName.logExcerpt)", keywords: ["agent", "refuse"],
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
