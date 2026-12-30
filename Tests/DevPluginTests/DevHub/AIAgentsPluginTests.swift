import DevHubCore
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginAIAgents

@MainActor
struct AIAgentsPluginTests {
  private let hub = NotchHub(store: InMemoryStore())
  private let devHub = DevHub()
  private let id = AIAgentsPlugin.manifest.id

  private func start(
    isExecutableAvailable: @escaping AgentsModel.IsExecutableAvailable = { _, _ in true },
    _ behavior: @escaping @Sendable (AgentRun, ScriptedAgent.Emit) async throws -> Void
  )
    throws -> AgentsModel
  {
    try hub.plugins.register(AIAgentsPlugin.self) { [devHub] in
      AIAgentsPlugin(
        hub: devHub,
        makeRunner: { _, _ in ScriptedAgent(behavior: behavior) },
        isExecutableAvailable: isExecutableAvailable)
    }
    hub.plugins.setEnabled(true, for: id)
    let plugin = try #require(hub.plugins.activePlugin(id) as? AIAgentsPlugin)
    return try #require(plugin.model)
  }

  private func task(runner: String = "claude") -> AgentTask {
    AgentTask(title: "APP-1", runnerID: runner, prompt: "x", directory: URL(filePath: "/tmp"))
  }

  private nonisolated static let request = ApprovalRequest(
    id: "r1", toolName: "Bash", input: ["command": "make"])

  private nonisolated static func forever() async throws {
    try await Task.sleep(for: .seconds(3600))
  }

  @Test func idlePluginOffersRunnersAndDoesNothing() throws {
    #expect(!AIAgentsPlugin.manifest.isEnabledByDefault)
    #expect(AIAgentsPlugin.manifest.tabGroup == .devHub)
    let model = try start { _, _ in }
    #expect(devHub.agents === model)
    #expect(model.runners.map(\.id) == ["claude", "cursor", "antigravity", "codex"])
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
  }

  @Test func recordsASuccessfulRun() async throws {
    let model = try start { _, emit in
      emit(.started(sessionID: "s"))
      emit(.message("Hello"))
      emit(.toolUse(name: "Read", summary: "a.swift"))
      emit(.usage(TokenUsage(input: 1, output: 2)))
      emit(.finished(AgentResult(isSuccess: true, text: "Hello")))
    }
    try await model.run(task())
    let run = try #require(model.runs.first)
    #expect(run.status == .succeeded)
    #expect(run.log.map(\.text) == ["Hello", "Read: a.swift"])
    #expect(run.usage == TokenUsage(input: 1, output: 2))
    #expect(hub.activities.ranked.isEmpty)
    model.dismiss(run.id)
    #expect(model.runs.isEmpty)
  }

  @Test func reportsFailure() async throws {
    let model = try start { _, _ in throw AgentError.failed("No credit") }
    await #expect(throws: AgentError.failed("No credit")) { try await model.run(task()) }
    #expect(model.runs.first?.status == .failed("No credit"))
    await #expect(throws: AgentError.unknownRunner("gone")) {
      try await model.run(task(runner: "gone"))
    }
  }

  @Test(arguments: [("approve", ApprovalDecision.approve), ("deny", .deny)])
  func approvalIsCriticalAndAnsweredFromThePalette(
    command: String, expected: ApprovalDecision
  ) async throws {
    let answer = Box<ApprovalDecision>()
    let model = try start { run, emit in
      emit(.approvalRequested(Self.request))
      answer.set(await run.decide(Self.request))
    }
    let run = Task { try await model.run(task()) }
    try await waitUntil { model.nextApproval != nil }
    let activity = try #require(hub.activities.ranked.first?.activity)
    #expect(activity.priority == .critical)
    #expect(activity.content == .text("Approve?"))

    let match = try #require(hub.commands.search("").first { $0.id.key == command })
    #expect(hub.commands.perform(match.id))
    try await run.value
    #expect(answer.value == expected)
    #expect(model.nextApproval == nil)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func withdrawnApprovalIsDropped() async throws {
    let (withdraw, triggerWithdraw) = AsyncStream<Void>.makeStream()
    let model = try start { run, emit in
      async let decision = run.decide(Self.request)
      for await _ in withdraw { break }
      emit(.approvalWithdrawn(id: "r1"))
      #expect(await decision == .deny)
    }
    let runTask = Task { try await model.run(task()) }
    try await waitUntil { model.nextApproval != nil }
    triggerWithdraw.yield()
    triggerWithdraw.finish()
    try await runTask.value
    #expect(model.nextApproval == nil)
  }

  @Test func approvalWithdrawnBeforeDecisionIsDeniedImmediately() async throws {
    let (ask, triggerAsk) = AsyncStream<Void>.makeStream()
    let model = try start { run, emit in
      emit(.approvalWithdrawn(id: "r1"))
      emit(.started(sessionID: "s"))
      for await _ in ask { break }
      #expect(await run.decide(Self.request) == .deny)
    }
    let runTask = Task { try await model.run(task()) }
    try await waitUntil { model.runs.first?.currentStep == "Working" }
    triggerAsk.yield()
    triggerAsk.finish()
    try await runTask.value
    #expect(model.nextApproval == nil)
  }

  @Test func concurrentRunsIsolateIdenticalApprovalIDs() async throws {
    let firstAnswer = Box<ApprovalDecision>()
    let secondAnswer = Box<ApprovalDecision>()
    let (withdrawSecond, triggerWithdrawSecond) = AsyncStream<Void>.makeStream()
    let model = try start { run, emit in
      if run.prompt == "first" {
        firstAnswer.set(await run.decide(Self.request))
      } else {
        async let decision = run.decide(Self.request)
        for await _ in withdrawSecond { break }
        emit(.approvalWithdrawn(id: Self.request.id))
        secondAnswer.set(await decision)
      }
    }
    let firstTask = Task {
      try await model.run(
        AgentTask(
          title: "APP-1", runnerID: "claude", prompt: "first", directory: URL(filePath: "/tmp")))
    }
    try await waitUntil { model.nextApproval?.run.title == "APP-1" }

    let secondTask = Task {
      try await model.run(
        AgentTask(
          title: "APP-2", runnerID: "claude", prompt: "second", directory: URL(filePath: "/tmp")))
    }
    try await waitUntil {
      model.runs.first { $0.title == "APP-2" }?.approvals.isEmpty == false
    }
    triggerWithdrawSecond.yield()
    triggerWithdrawSecond.finish()
    try await secondTask.value
    #expect(secondAnswer.value == .deny)
    // Withdrawing r1 in APP-2 must not withdraw APP-1's r1.
    let pending = try #require(model.nextApproval)
    #expect(pending.run.title == "APP-1")
    model.resolve(
      AgentsModel.ApprovalKey(runID: pending.run.id, requestID: pending.request.id), .approve)
    try await firstTask.value
    #expect(firstAnswer.value == .approve)
  }

  @Test func cancelStopsTheAgentAndItsApproval() async throws {
    let model = try start { run, _ in
      #expect(await run.decide(Self.request) == .deny)
      try await Self.forever()
    }
    let run = Task { try await model.run(task()) }
    try await waitUntil { model.nextApproval != nil }
    model.cancel(try #require(model.runs.first?.id))
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(model.runs.first?.status == .cancelled)
    #expect(model.nextApproval == nil)
  }

  @Test func cancellingTheCallerStopsTheAgent() async throws {
    let model = try start { _, _ in try await Self.forever() }
    let run = Task { try await model.run(task()) }
    try await waitUntil { model.runs.first?.isRunning == true }
    run.cancel()
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(model.runs.first?.status == .cancelled)
  }

  @Test func boundsHistoryAndLog() async throws {
    let model = try start { _, emit in
      for index in 0..<(AgentRunRecord.maximumLogEntries + 10) { emit(.message("\(index)")) }
    }
    for _ in 0..<(AgentsModel.maximumFinishedRuns + 2) { try await model.run(task()) }
    #expect(model.runs.count == AgentsModel.maximumFinishedRuns)
    #expect(model.runs.first?.log.count == AgentRunRecord.maximumLogEntries)
    #expect(model.runs.first?.log.last?.text == "309")
  }

  @Test func disablingStopsTheAgentAndLeavesNothingBehind() async throws {
    let isStarted = Box<Bool>()
    let isStopped = Box<Bool>()
    weak var model: AgentsModel?
    let run: Task<Void, any Error>
    do {
      let active = try start { _, emit in
        emit(.started(sessionID: "s"))
        isStarted.set(true)
        do { try await Self.forever() } catch { isStopped.set(true) }
        throw CancellationError()
      }
      model = active
      let agentTask = task()
      run = Task { [weak active] in try await active?.run(agentTask) }
      // The run is listed before the agent starts, and an agent disabled by then never does.
      try await waitUntil { isStarted.value == true }
    }
    hub.plugins.setEnabled(false, for: id)
    #expect(devHub.agents == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    await #expect(throws: CancellationError.self) { try await run.value }
    try await waitUntil { isStopped.value == true && model == nil }
  }

  // MARK: Executable availability

  @Test func filtersTemplatesAndCustomAgentsToInstalledExecutables() throws {
    let folder = try TemporaryFolder()
    let suffix = UUID().uuidString
    let installedName = "notch-test-cli-present-\(suffix)"
    let missingName = "notch-test-cli-missing-\(suffix)"
    let nonExecutableName = "notch-test-cli-nonexec-\(suffix)"
    let customName = "notch-test-custom-\(suffix)"
    let relativeCustomName = "notch-test-relative-\(suffix)"

    try folder.write("#!/bin/sh\n", to: "bin/\(installedName)", isExecutable: true)
    try folder.write("text", to: "bin/\(nonExecutableName)")
    try folder.write("#!/bin/sh\n", to: "bin/\(customName)", isExecutable: true)
    try folder.write("#!/bin/sh\n", to: "bin/\(relativeCustomName)", isExecutable: true)

    let presentTemplate = RunnerTemplate(
      id: "present", name: "Present", executable: installedName,
      arguments: ["--", "{prompt}"], format: .cursor, promptDelivery: .argument)
    let missingTemplate = RunnerTemplate(
      id: "missing", name: "Missing", executable: missingName,
      arguments: ["--", "{prompt}"], format: .cursor, promptDelivery: .argument)
    let nonExecTemplate = RunnerTemplate(
      id: "nonexec", name: "NonExec", executable: nonExecutableName,
      arguments: ["--", "{prompt}"], format: .cursor, promptDelivery: .argument)
    let validCustom = CustomAgentDefinition(
      id: "custom-ok", name: "Custom OK", executable: folder.path("bin/\(customName)"),
      arguments: ["--", "{prompt}"])
    let missingCustom = CustomAgentDefinition(
      id: "custom-missing", name: "Custom Missing", executable: folder.path("bin/nope-\(suffix)"),
      arguments: ["--", "{prompt}"])
    let relativeCustom = CustomAgentDefinition(
      id: "custom-rel", name: "Custom Relative", executable: relativeCustomName,
      arguments: ["--", "{prompt}"])

    let model = try start(
      isExecutableAvailable: AgentsModel.defaultIsExecutableAvailable
    ) { _, _ in }
    model.configuration.toolDirectories = [folder.path("bin")]
    model.configuration.templates = [presentTemplate, missingTemplate, nonExecTemplate]
    model.configuration.customAgents = [validCustom, missingCustom, relativeCustom]

    #expect(model.runners.map(\.id) == ["present", "custom-ok"])
    #expect(model.isAvailable(presentTemplate))
    #expect(!model.isAvailable(missingTemplate))
    #expect(!model.isAvailable(nonExecTemplate))
    #expect(model.isAvailable(validCustom))
    #expect(!model.isAvailable(missingCustom))
    #expect(!model.isAvailable(relativeCustom))
  }

  @Test func updatesAvailabilityOnConfigurationChangesAndRefresh() throws {
    let folder = try TemporaryFolder()
    let cliName = "notch-test-dynamic-\(UUID().uuidString)"
    let template = RunnerTemplate(
      id: "dynamic", name: "Dynamic", executable: cliName,
      arguments: ["--", "{prompt}"], format: .cursor, promptDelivery: .argument)

    let model = try start(
      isExecutableAvailable: AgentsModel.defaultIsExecutableAvailable
    ) { _, _ in }
    model.configuration.templates = [template]
    #expect(model.runners.isEmpty)
    #expect(!model.isAvailable(template))

    try folder.write("#!/bin/sh\n", to: "bin/\(cliName)", isExecutable: true)
    // Changing toolDirectories triggers an immediate refresh.
    model.configuration.toolDirectories = [folder.path("bin")]
    #expect(model.runners.map(\.id) == ["dynamic"])
    #expect(model.isAvailable(template))

    // Removing the file on disk is picked up on refreshRunners().
    try FileManager.default.removeItem(atPath: folder.path("bin/\(cliName)"))
    model.refreshRunners()
    #expect(model.runners.isEmpty)
    #expect(!model.isAvailable(template))

    // Creating the file again is picked up on refreshRunners().
    try folder.write("#!/bin/sh\n", to: "bin/\(cliName)", isExecutable: true)
    model.refreshRunners()
    #expect(model.runners.map(\.id) == ["dynamic"])
    #expect(model.isAvailable(template))
  }

  @Test func customAgentCannotShadowUninstalledBuiltInTemplateID() throws {
    let folder = try TemporaryFolder()
    let suffix = UUID().uuidString
    try folder.write("#!/bin/sh\n", to: "bin/imposter", isExecutable: true)
    let missingClaude = RunnerTemplate(
      id: "claude", name: "Claude Code", executable: "notch-test-missing-claude-\(suffix)",
      arguments: ["--", "{prompt}"], format: .claudeCode, promptDelivery: .claudeControlProtocol)
    let imposter = CustomAgentDefinition(
      id: "claude", name: "Imposter", executable: folder.path("bin/imposter"),
      arguments: ["--", "{prompt}"])

    let model = try start(
      isExecutableAvailable: AgentsModel.defaultIsExecutableAvailable
    ) { _, _ in }
    model.configuration.templates = [missingClaude]
    model.configuration.customAgents = [imposter]

    #expect(model.runners.isEmpty)
    #expect(!model.isAvailable(missingClaude))
    #expect(!model.isAvailable(imposter))
  }

  @Test func skipsFilesystemProbeForNonExecutableEditsAndUpdatesNamesInPlace() throws {
    let probes = Mutex(0)
    let model = try start(
      isExecutableAvailable: { executable, _ in
        probes.withLock { $0 += 1 }
        return executable != "missing"
      },
      { _, _ in }
    )

    let template = RunnerTemplate(
      id: "t1", name: "One", executable: "one",
      arguments: ["--", "{prompt}"], format: .claudeCode, promptDelivery: .claudeControlProtocol)
    let duplicate = RunnerTemplate(
      id: "t1", name: "Dup", executable: "one-dup",
      arguments: ["--", "{prompt}"], format: .claudeCode, promptDelivery: .claudeControlProtocol)
    let custom = CustomAgentDefinition(
      id: "c1", name: "Custom", executable: "/bin/custom", arguments: ["--", "{prompt}"])

    model.configuration.templates = [template, duplicate]
    model.configuration.customAgents = [custom]
    probes.withLock { $0 = 0 }

    // Renaming updates runner display names without probing executables and keeps deduplicated order.
    model.configuration.templates[0].name = "One Renamed"
    #expect(probes.withLock { $0 } == 0)
    #expect(
      model.runners == [
        RunnerDescriptor(id: "t1", name: "One Renamed"),
        RunnerDescriptor(id: "c1", name: "Custom"),
      ])

    model.configuration.templates[1].name = "Dup Renamed"
    #expect(probes.withLock { $0 } == 0)
    #expect(
      model.runners == [
        RunnerDescriptor(id: "t1", name: "One Renamed"),
        RunnerDescriptor(id: "c1", name: "Custom"),
      ])

    model.configuration.customAgents[0].name = "Custom Renamed"
    #expect(probes.withLock { $0 } == 0)
    #expect(
      model.runners == [
        RunnerDescriptor(id: "t1", name: "One Renamed"),
        RunnerDescriptor(id: "c1", name: "Custom Renamed"),
      ])

    // Editing non-executable fields does not re-probe.
    model.configuration.templates[0].arguments = ["--alt", "{prompt}"]
    model.configuration.templates[0].format = .cursor
    model.configuration.templates[0].promptDelivery = .argument
    model.configuration.customAgents[0].arguments = ["--alt", "{prompt}"]
    model.configuration.confirm(model.configuration.customAgents[0])
    #expect(probes.withLock { $0 } == 0)

    // Editing template executable, custom executable, or toolDirectories DOES re-probe.
    model.configuration.templates[0].executable = "one-moved"
    #expect(probes.withLock { $0 } > 0)

    probes.withLock { $0 = 0 }
    model.configuration.customAgents[0].executable = "/bin/custom-moved"
    #expect(probes.withLock { $0 } > 0)

    probes.withLock { $0 = 0 }
    model.configuration.toolDirectories = ["/opt/tools/bin"]
    #expect(probes.withLock { $0 } > 0)
  }

  @Test func rejectsUnnormalizedCustomAgentExecutablePath() throws {
    let probedExecutables = Mutex<[String]>([])
    let model = try start(
      isExecutableAvailable: { executable, _ in
        probedExecutables.withLock { $0.append(executable) }
        return true
      },
      { _, _ in }
    )

    let unnormalized = CustomAgentDefinition(
      id: "unnormalized", name: "Unnormalized", executable: "/usr/../bin/tool",
      arguments: ["--", "{prompt}"])
    model.configuration.templates = []
    probedExecutables.withLock { $0.removeAll() }
    model.configuration.customAgents = [unnormalized]

    #expect(model.runners.isEmpty)
    #expect(!model.isAvailable(unnormalized))
    #expect(probedExecutables.withLock { $0 }.isEmpty)
  }
}
