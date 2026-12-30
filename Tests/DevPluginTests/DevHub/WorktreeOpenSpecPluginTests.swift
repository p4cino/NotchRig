import DevHubCore
import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginWorktreeOpenSpec

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

/// Writes the files a real agent would write.
@MainActor
private final class AgentStub: AgentService {
  var runners = [RunnerDescriptor(id: "claude", name: "Claude Code")]
  private(set) var refreshCount = 0
  private(set) var tasks: [AgentTask] = []
  /// Runs instead of the default behavior.
  var behavior: ((AgentTask) async throws -> Void)?

  func refreshRunners() { refreshCount += 1 }

  func run(_ task: AgentTask) async throws {
    tasks.append(task)
    if let behavior { return try await behavior(task) }
    let isApplying = task.prompt.hasPrefix("/openspec-apply-change")
    let change = task.directory.appending(path: "openspec/changes/app-1-add-login")
    try FileManager.default.createDirectory(at: change, withIntermediateDirectories: true)
    try Data("# Why".utf8).write(to: change.appending(path: "proposal.md"))
    try Data((isApplying ? "- [x] a" : "- [ ] a").utf8)
      .write(to: change.appending(path: "tasks.md"))
  }
}

@MainActor
struct WorktreeOpenSpecPluginTests {
  private let store = InMemoryStore()
  private let hub: NotchRig
  private let devHub = DevHub()
  private let agents = AgentStub()
  private let repository: TemporaryRepository
  private let key: IssueKey
  private let id = WorktreeOpenSpecPlugin.manifest.id

  init() async throws {
    hub = NotchRig(store: store)
    repository = try await TemporaryRepository()
    try repository.installOpenSpec()
    key = try issueKey("APP-1")
    devHub.connect(agents: agents)
    try hub.plugins.register(WorktreeOpenSpecPlugin.self) { [devHub, repository] in
      WorktreeOpenSpecPlugin(
        hub: devHub, processes: repository.processes, tools: repository.tools)
    }
    hub.plugins.setEnabled(true, for: WorktreeOpenSpecPlugin.manifest.id)
  }

  private var folder: TemporaryFolder { repository.folder }

  private func activeModel(isMapped: Bool = true) throws -> WorkspaceModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? WorktreeOpenSpecPlugin)
    let model = try #require(plugin.model)
    if isMapped { model.configuration.mappings = [repository.mapping()] }
    return model
  }

  private func request(_ mode: WorkflowMode) -> WorkRequest {
    WorkRequest(
      item: WorkItem(key: key, summary: "Add login"), mode: mode, runner: agents.runners[0])
  }

  private func run(_ mode: WorkflowMode, with model: WorkspaceModel) async throws {
    model.start(request(mode))
    #expect(model.records.first?.isBusy == true)
    try await waitUntil { model.records.first?.isBusy != true }
  }

  private func remoteBranches() async throws -> String {
    try await repository.git("branch", "--list", "feat/*", in: "origin.git")
  }

  // MARK: Workflow

  @Test func proposeStopsForReviewAndApplyContinues() async throws {
    let model = try activeModel()
    try await run(.propose, with: model)
    let record = try #require(model.records.first)
    #expect(record.phase == .awaitingReview)
    #expect(record.proposal?.name == "app-1-add-login")
    #expect(record.worktree?.branch.rawValue == "feat/APP-1-add-login")
    #expect(agents.tasks.count == 1)
    #expect(hub.activities.ranked.first?.activity.content == .text("Review"))
    #expect(model.status(of: key) == "Ready for review")

    let command = try #require(hub.commands.search("").first)
    #expect(command.id.key == "apply.APP-1")
    #expect(hub.commands.perform(command.id))
    try await waitUntil { model.records.first?.phase == .done }
    #expect(agents.tasks.count == 2)
    #expect(agents.tasks.last?.prompt.hasPrefix("/openspec-apply-change app-1-add-login") == true)
    #expect(model.records.first?.canApply == false)
    #expect(try await remoteBranches().isEmpty)

    model.acknowledgeResults()
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func proposeAndApplyRunsTheAgentTwiceWithoutPushing() async throws {
    let model = try activeModel()
    try await run(.proposeAndApply, with: model)
    #expect(model.records.first?.phase == .done)
    #expect(agents.tasks.count == 2)
    #expect(agents.tasks.allSatisfy { $0.directory.lastPathComponent == "APP-1" })
    #expect(agents.tasks.allSatisfy { $0.environment == PushGuard.environment })
    #expect(try await remoteBranches().isEmpty)
    let log = try String(contentsOfFile: folder.path("openspec.log"), encoding: .utf8)
    #expect(log == "init --tools claude,cursor,antigravity\n")
  }

  @Test func pushesOnlyAfterOptingIn() async throws {
    let model = try activeModel()
    #expect(!model.configuration.pushesAfterApply)
    model.configuration.pushesAfterApply = true
    try await run(.proposeAndApply, with: model)
    #expect(model.records.first?.phase == .done)
    #expect(try await remoteBranches().contains("feat/APP-1-add-login"))
  }

  @Test func stopsWhenTheAgentWroteNoProposal() async throws {
    let model = try activeModel()
    agents.behavior = { _ in }
    try await run(.proposeAndApply, with: model)
    #expect(agents.tasks.count == 1)
    let expected = OpenSpecError.missingProposal("app-1-add-login").description
    #expect(model.records.first?.phase == .failed(expected))
  }

  @Test func reportsAnOldOpenSpec() async throws {
    try repository.installOpenSpec(version: "1.3.0")
    let model = try activeModel()
    try await run(.propose, with: model)
    #expect(agents.tasks.isEmpty)
    #expect(model.records.first?.isFailed == true)
    // The next refresh must not hide the failure.
    model.refresh()
    try await waitUntil { model.records.first?.worktree != nil }
    #expect(model.records.first?.isFailed == true)
  }

  @Test func cancelKeepsTheWorktree() async throws {
    let model = try activeModel()
    agents.behavior = { _ in try await Task.sleep(for: .seconds(3600)) }
    model.start(request(.propose))
    try await waitUntil { model.records.first?.phase == .agentRunning(.propose) }
    #expect(model.obstacle(to: key)?.message == "APP-1 is already running.")
    #expect(model.obstacle(to: key)?.kind == .busy)
    model.cancel(key)
    try await waitUntil { model.records.first?.phase == .cancelled }
    #expect(folder.exists("worktrees/APP-1"))
    #expect(model.obstacle(to: key) == nil)
  }

  // MARK: Obstacles

  @Test func explainsWhyWorkCannotStart() throws {
    let model = try activeModel(isMapped: false)
    #expect(model.obstacle(to: key)?.message.contains("Connect APP to a repository") == true)
    #expect(model.obstacle(to: key)?.kind == .workspaceConfiguration(projectPrefix: "APP"))
    var mapping = repository.mapping()
    mapping.baseBranch = "--evil"
    model.configuration.mappings = [mapping]
    #expect(model.obstacle(to: key)?.message == RepoMapping.Problem.invalidBaseBranch.description)
    #expect(model.obstacle(to: key)?.kind == .workspaceConfiguration(projectPrefix: "APP"))
    model.start(request(.propose))
    #expect(model.records.isEmpty)
    model.configuration.mappings = [repository.mapping()]
    #expect(model.obstacle(to: key) == nil)
    agents.runners = []
    #expect(model.obstacle(to: key)?.message == "No installed AI agent CLI found.")
    #expect(model.obstacle(to: key)?.kind == .agentsConfiguration)
    #expect(model.applyUnavailableReason == "No installed AI agent CLI found.")
    devHub.disconnectAgents()
    #expect(model.obstacle(to: key)?.message.contains("AI Agents") == true)
    #expect(model.obstacle(to: key)?.kind == .agentsConfiguration)
    #expect(model.applyUnavailableReason == "AI Agents is off")
  }

  @Test func focusProjectConfigurationRequestsDraftsAndConsumesPendingPrefix() throws {
    let model = try activeModel(isMapped: false)

    // 1. Focusing an unconfigured prefix yields a draft without mutating persisted mappings.
    model.focusProjectConfiguration(for: " DRES ")
    #expect(model.configuration.mappings.isEmpty)
    #expect(model.projectFocusRequest?.target == .draft(projectPrefix: "DRES"))

    let firstRequestID = try #require(model.projectFocusRequest?.id)
    model.consumeProjectFocusRequest(firstRequestID)
    #expect(model.projectFocusRequest == nil)

    // 2. Saving a mapping allows subsequent focus requests to match it case-insensitively.
    let dres = RepoMapping(projectPrefix: "DRES", localRepoPath: "", worktreesRoot: "")
    model.addMapping(dres)
    model.focusProjectConfiguration(for: "dres")
    #expect(model.configuration.mappings.count == 1)
    #expect(model.projectFocusRequest?.target == .existing(dres.id))

    // 3. Focusing another unconfigured prefix still leaves mappings untouched.
    model.focusProjectConfiguration(for: "APP")
    #expect(model.configuration.mappings.count == 1)
    #expect(model.projectFocusRequest?.target == .draft(projectPrefix: "APP"))

    // 4. Focusing while the plugin is off delivers the draft once on start.
    hub.plugins.setEnabled(false, for: id)
    devHub.focusWorkspaceProject("OPS")
    hub.plugins.setEnabled(true, for: id)
    let restarted = try #require(
      (hub.plugins.activePlugin(id) as? WorktreeOpenSpecPlugin)?.model)
    #expect(restarted.configuration.mappings.contains { $0.projectPrefix == "OPS" } == false)
    #expect(restarted.projectFocusRequest?.target == .draft(projectPrefix: "OPS"))

    // Starting again must not re-deliver the consumed prefix.
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    let restartedAgain = try #require(
      (hub.plugins.activePlugin(id) as? WorktreeOpenSpecPlugin)?.model)
    #expect(restartedAgain.projectFocusRequest == nil)

    // 5. Clearing a pending focus prevents stale delivery on a later start.
    hub.plugins.setEnabled(false, for: id)
    devHub.focusWorkspaceProject("STALE")
    devHub.clearPendingWorkspaceFocus()
    hub.plugins.setEnabled(true, for: id)
    let afterClear = try #require(
      (hub.plugins.activePlugin(id) as? WorktreeOpenSpecPlugin)?.model)
    #expect(afterClear.projectFocusRequest == nil)
  }

  @Test func blankWorktreesRootRunsNextToRepository() async throws {
    let model = try activeModel(isMapped: false)
    let autoMapping = RepoMapping(
      projectPrefix: "APP",
      localRepoPath: folder.path("repo"),
      worktreesRoot: ""
    )
    model.configuration.mappings = [autoMapping]
    #expect(model.obstacle(to: key) == nil)
    try await run(.propose, with: model)
    #expect(model.records.first?.phase == .awaitingReview)
    #expect(folder.exists("repo-worktrees/APP-1"))
    #expect(agents.tasks.first?.directory.lastPathComponent == "APP-1")
    #expect(
      agents.tasks.first?.directory.deletingLastPathComponent().lastPathComponent
        == "repo-worktrees"
    )
  }

  #if os(macOS)
    @Test func workspaceSettingsViewLaysOutWithPickersCleanly() throws {
      let model = try activeModel()
      let controller = NSHostingController(rootView: Form { WorkspaceSettingsView(model: model) })
      let size = controller.sizeThatFits(in: CGSize(width: 520, height: 600))
      #expect(size.width > 0)
      #expect(size.height > 0)

      let view = controller.view
      view.frame = NSRect(origin: .zero, size: NSSize(width: 520, height: 600))
      view.layoutSubtreeIfNeeded()
      #expect(view.frame.width == 520)
      #expect(view.frame.height == 600)
    }
  #endif

  @Test func refreshUpdatesAgentRunners() throws {
    let model = try activeModel()
    let before = agents.refreshCount
    model.refresh()
    #expect(agents.refreshCount == before + 1)
  }

  // MARK: Existing worktrees

  @Test func findsWorktreesOfEarlierSessionsAndRemovesThem() async throws {
    let model = try activeModel()
    try await run(.propose, with: model)
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)

    // The mapping comes from the stored preferences this time.
    let restored = try activeModel(isMapped: false)
    #expect(restored.records.isEmpty)
    restored.refresh()
    try await waitUntil { !restored.records.isEmpty }
    #expect(restored.records.first?.phase == .awaitingReview)
    #expect(restored.applyRunner?.id == "claude")

    restored.remove(key)
    try await waitUntil { restored.records.first?.changesBlockingRemoval != nil }
    #expect(restored.records.first?.phase == .awaitingReview)
    let broken = RepoMapping(
      projectPrefix: "OTH", localRepoPath: folder.path("missing"),
      worktreesRoot: folder.path("other-worktrees"))
    restored.configuration.mappings = [repository.mapping(), repository.mapping(), broken]
    restored.refresh()
    try await waitUntil { restored.notice != nil }
    #expect(restored.records.count == 1)
    #expect(restored.records.first?.changesBlockingRemoval != nil)
    restored.configuration.mappings = [repository.mapping()]
    restored.keepWorktree(key)
    #expect(restored.records.first?.changesBlockingRemoval == nil)
    #expect(folder.exists("worktrees/APP-1"))

    restored.remove(key, discardingChanges: true)
    try await waitUntil { restored.records.isEmpty }
    #expect(!folder.exists("worktrees/APP-1"))
    #expect(hub.activities.ranked.isEmpty)
    #expect(try await repository.git("branch", "--list", "feat/*").contains("feat/APP-1"))
  }

  @Test func removingAWorktreeSupersedesAStaleRefreshAndClearsItsCommand() async throws {
    let otherRepository = try await TemporaryRepository()
    let otherRepoDirectory = otherRepository.folder.url.appending(path: "repo")
    let pausingProcesses = PausingWorktreeListProcesses(
      wrapping: repository.processes, pausingListIn: otherRepoDirectory)
    let localHub = NotchRig(store: InMemoryStore())
    let localDevHub = DevHub()
    localDevHub.connect(agents: agents)
    try localHub.plugins.register(WorktreeOpenSpecPlugin.self) { [localDevHub, repository] in
      WorktreeOpenSpecPlugin(
        hub: localDevHub, processes: pausingProcesses, tools: repository.tools)
    }
    localHub.plugins.setEnabled(true, for: id)
    let plugin = try #require(localHub.plugins.activePlugin(id) as? WorktreeOpenSpecPlugin)
    let model = try #require(plugin.model)
    let otherMapping = RepoMapping(
      projectPrefix: "OTH",
      localRepoPath: otherRepository.folder.path("repo"),
      worktreesRoot: otherRepository.folder.path("worktrees"))
    model.configuration.mappings = [repository.mapping(), otherMapping]

    try await run(.propose, with: model)
    #expect(model.records.map(\.key) == [key])

    // Start a refresh that enumerates APP-1 on disk, then pauses on the second repository.
    pausingProcesses.arm()
    model.refresh()
    try await waitUntil { pausingProcesses.pauseCount == 1 }

    // Removing APP-1 must cancel that stale refresh, clear Cancel APP-1 immediately, and start a
    // fresh refresh whose results exclude APP-1.
    model.remove(key, discardingChanges: true)
    try await waitUntil { model.records.isEmpty }
    try await waitUntil { pausingProcesses.pauseCount == 2 }
    #expect(localHub.commands.search("").isEmpty)
    #expect(localHub.activities.ranked.isEmpty)

    pausingProcesses.releaseAll()
    try await waitUntil { pausingProcesses.completedCount == 1 }
    await settle()
    #expect(model.records.isEmpty)
    #expect(!folder.exists("worktrees/APP-1"))
    #expect(localHub.commands.search("").isEmpty)
  }

  @Test func failureWithoutAWorktreeCanBeDismissed() async throws {
    let model = try activeModel()
    try folder.write("mine", to: "worktrees/APP-1/file.txt")
    try await run(.propose, with: model)
    #expect(model.records.first?.isFailed == true)
    model.dismiss(key)
    #expect(model.records.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
  }

  // MARK: Lifecycle

  @Test func idlePluginStartsNoProcess() async throws {
    let processes = ScriptedProcesses()
    let hub = NotchRig(store: InMemoryStore())
    let devHub = DevHub()
    try hub.plugins.register(WorktreeOpenSpecPlugin.self) {
      WorktreeOpenSpecPlugin(hub: devHub, processes: processes)
    }
    hub.plugins.setEnabled(true, for: WorktreeOpenSpecPlugin.manifest.id)
    await settle()
    #expect(!WorktreeOpenSpecPlugin.manifest.isEnabledByDefault)
    #expect(WorktreeOpenSpecPlugin.manifest.tabGroup == .devHub)
    #expect(devHub.workspaces != nil)
    #expect(processes.commands.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
  }

  @Test func disabledPluginIsNeverCreated() throws {
    let store = InMemoryStore()
    let first = NotchRig(store: store)
    try first.plugins.register(WorktreeOpenSpecPlugin.self) {
      WorktreeOpenSpecPlugin(hub: DevHub())
    }
    first.plugins.setEnabled(false, for: id)

    let second = NotchRig(store: store)
    try second.plugins.register(WorktreeOpenSpecPlugin.self) {
      Issue.record("A disabled plugin must not be instantiated.")
      return WorktreeOpenSpecPlugin(hub: DevHub())
    }
    #expect(second.plugins.activePlugin(id) == nil)
  }

  @Test func disablingStopsWorkAndLeavesNothingBehind() async throws {
    weak var model: WorkspaceModel?
    let isStopped = Box<Bool>()
    agents.behavior = { _ in
      do { try await Task.sleep(for: .seconds(3600)) } catch { isStopped.set(true) }
      throw CancellationError()
    }
    do {
      let active = try activeModel()
      model = active
      active.start(request(.propose))
      try await waitUntil { active.records.first?.phase == .agentRunning(.propose) }
    }
    hub.plugins.setEnabled(false, for: id)
    #expect(devHub.workspaces == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    try await waitUntil { isStopped.value == true && model == nil }
  }
}

/// Pauses `git worktree list` in a specific repository so tests can deterministically interleave
/// worktree removal with an in-flight refresh that already saw the removed worktree.
private final class PausingWorktreeListProcesses: ProcessRunning {
  private struct State {
    var armed = false
    var pauses = 0
    var completed = 0
    var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  }

  private let underlying: any ProcessRunning
  private let pausedDirectory: String
  private let state = Mutex(State())

  init(wrapping underlying: any ProcessRunning, pausingListIn directory: URL) {
    self.underlying = underlying
    pausedDirectory = GitCommands.path(directory.standardizedFileURL)
  }

  var pauseCount: Int { state.withLock { $0.pauses } }
  var completedCount: Int { state.withLock { $0.completed } }

  func arm() {
    state.withLock { $0.armed = true }
  }

  func releaseAll() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.armed = false
      let pending = Array(state.waiters.values)
      state.waiters.removeAll()
      return pending
    }
    for waiter in waiters { waiter.resume() }
  }

  func events(
    of command: ProcessCommand, input: AsyncStream<Data>?
  ) -> AsyncThrowingStream<ProcessEvent, any Error> {
    let shouldPause =
      command.executable.lastPathComponent == "git"
      && command.arguments.starts(with: ["worktree", "list"])
      && command.directory.map { GitCommands.path($0.standardizedFileURL) } == pausedDirectory
      && state.withLock { $0.armed }
    guard shouldPause else { return underlying.events(of: command, input: input) }

    return AsyncThrowingStream { continuation in
      let waiterID = UUID()
      let task = Task {
        await withTaskCancellationHandler {
          await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let shouldResumeNow = state.withLock { state -> Bool in
              guard state.armed, !Task.isCancelled else { return true }
              state.pauses += 1
              state.waiters[waiterID] = waiter
              return false
            }
            if shouldResumeNow { waiter.resume() }
          }
        } onCancel: {
          state.withLock { $0.waiters.removeValue(forKey: waiterID) }?.resume()
        }
        guard !Task.isCancelled else {
          continuation.finish(throwing: CancellationError())
          return
        }
        do {
          for try await event in underlying.events(of: command, input: input) {
            continuation.yield(event)
          }
          state.withLock { $0.completed += 1 }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
