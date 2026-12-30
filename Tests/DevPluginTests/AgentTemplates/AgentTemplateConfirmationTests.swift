import DevHubCore
import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginAIAgents

@MainActor
struct AgentTemplateConfirmationTests {
  private let hub = NotchHub(store: InMemoryStore())
  private let devHub = DevHub()
  private let id = AIAgentsPlugin.manifest.id
  private let folder: TemporaryFolder
  private let tool: String
  private let marker = "TICKET-TEXT-\(UUID().uuidString)"

  init() throws {
    folder = try TemporaryFolder()
    try folder.write("#!/bin/sh\n", to: "bin/tool", isExecutable: true)
    tool = folder.path("bin/tool")
  }

  private func definition(
    name: String = "My CLI", arguments: [String] = ["--title={ticket.title}", "--", "{prompt}"]
  ) -> CustomAgentDefinition {
    CustomAgentDefinition(id: "mine", name: name, executable: tool, arguments: arguments)
  }

  private func start(
    _ processes: any ProcessRunning, definition custom: CustomAgentDefinition? = nil
  ) throws -> AgentsModel {
    try hub.plugins.register(AIAgentsPlugin.self) { [devHub] in
      AIAgentsPlugin(
        hub: devHub,
        makeRunner: { _, _ in ScriptedAgent { _, _ in } },
        makeCustomRunner: { command, tools in
          CustomAgentRunner(command: command, tools: tools, processes: processes)
        },
        isExecutableAvailable: { _, _ in true })
    }
    hub.plugins.setEnabled(true, for: AIAgentsPlugin.manifest.id)
    let plugin = try #require(hub.plugins.activePlugin(id) as? AIAgentsPlugin)
    let model = try #require(plugin.model)
    if let custom { #expect(model.configuration.saveCustomAgent(custom).isEmpty) }
    return model
  }

  private func task(
    title: String? = nil, prompt: String = "/openspec-propose x", hasTicket: Bool = true
  ) throws -> AgentTask {
    let key = try #require(IssueKey("APP-1"))
    return AgentTask(
      title: "APP-1", runnerID: "mine", prompt: prompt, directory: folder.url,
      ticket: hasTicket ? AgentTicket(key: key, title: title ?? marker, details: "d") : nil)
  }

  private func answer(_ command: String) throws {
    let match = try #require(hub.commands.search("").first { $0.id.key == command })
    #expect(hub.commands.perform(match.id))
  }

  // MARK: Nothing happens by itself

  @Test func savingAndStartingRunNothingAndAskNothing() throws {
    let processes = ScriptedProcesses()
    let model = try start(processes, definition: definition())
    #expect(model.runners.map(\.id) == ["claude", "cursor", "antigravity", "codex", "mine"])
    #expect(model.runners.last?.name == "My CLI")
    #expect(model.runs.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    #expect(processes.commands.isEmpty)
  }

  // MARK: First run

  @Test func theFirstRunShowsTheExactCommandAndWaitsForApproval() async throws {
    let processes = ScriptedProcesses([.outputLine("done"), .exited(status: 0)])
    let model = try start(processes, definition: definition())
    let run = Task { [task = try task()] in try await model.run(task) }
    try await waitUntil { model.nextApproval != nil }

    let (record, request) = try #require(model.nextApproval)
    #expect(request.toolName == "Run Custom Agent “My CLI”")
    #expect(request.details.contains("First run of “My CLI”"))
    #expect(request.details.contains(#"Executable: "\#(tool)""#))
    #expect(
      request.details.contains(#"Working directory: "\#(folder.url.path(percentEncoded: false))""#))
    #expect(request.details.contains(#"1. "--title=\#(marker)""#))
    #expect(request.details.contains(#"2. "--""#))
    #expect(request.details.contains(#"3. "/openspec-propose x""#))
    #expect(record.runnerName == "My CLI")
    let activity = try #require(hub.activities.ranked.first?.activity)
    #expect(activity.priority == .critical)
    #expect(processes.commands.isEmpty, "Nothing may start before the user approves")
    #expect(!model.configuration.isConfirmed(definition()))

    try answer("approve")
    try await run.value
    #expect(processes.commands.count == 1)
    #expect(
      processes.commands.first?.arguments == ["--title=\(marker)", "--", "/openspec-propose x"])
    #expect(model.configuration.isConfirmed(definition()))
    #expect(model.runs.first?.status == .succeeded)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func denyingStartsNothingAndConfirmsNothing() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes, definition: definition())
    let run = Task { [task = try task()] in try await model.run(task) }
    try await waitUntil { model.nextApproval != nil }
    try answer("deny")
    await #expect(throws: AgentError.notConfirmed) { try await run.value }
    #expect(processes.commands.isEmpty)
    #expect(!model.configuration.isConfirmed(definition()))
    #expect(model.runs.first?.status == .failed(AgentError.notConfirmed.description))
    #expect(model.nextApproval == nil)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func laterRunsOfTheSameDefinitionDoNotAskAgain() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes, definition: definition())
    var first = Task { [task = try task()] in try await model.run(task) }
    try await waitUntil { model.nextApproval != nil }
    try answer("approve")
    try await first.value

    // Different ticket text, same definition: the command changes, the program does not.
    first = Task { [task = try task(title: "--other", prompt: "again")] in
      try await model.run(task)
    }
    try await first.value
    #expect(processes.commands.count == 2)
    #expect(processes.commands.last?.arguments == ["--title=--other", "--", "again"])
    #expect(model.nextApproval == nil)
  }

  @Test func aRunnerIdOfABuiltInIsNotOfferedAsACustomAgent() throws {
    let model = try start(ScriptedProcesses())
    model.configuration.customAgents = [
      CustomAgentDefinition(id: "claude", name: "Imposter", executable: tool),
      definition(),
    ]
    #expect(
      model.runners.map(\.name) == [
        "Claude Code", "Cursor CLI", "Antigravity CLI", "Codex CLI", "My CLI",
      ])
  }

  @Test func twoCustomAgentsWithTheSameIdAreNeverGuessed() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes)
    model.configuration.customAgents = [
      definition(name: "A"), definition(name: "B", arguments: ["--", "{prompt}"]),
    ]
    #expect(model.runners.filter { $0.id == "mine" }.map(\.name) == ["A"])
    await #expect(throws: AgentError.self) { try await model.run(try task()) }
    #expect(model.runs.isEmpty)
    #expect(processes.commands.isEmpty)
  }

  @Test func deletingWhileTheQuestionIsOpenLeavesNoApproval() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes, definition: definition())
    let run = Task { [task = try task()] in try await model.run(task) }
    try await waitUntil { model.nextApproval != nil }
    model.configuration.removeCustomAgent(id: "mine")
    try answer("approve")
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(processes.commands.isEmpty)
    #expect(model.configuration.confirmedCustomAgents.isEmpty)
  }

  @Test func renamingKeepsTheApprovalButEditingTheCommandAsksAgain() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes, definition: definition())
    model.configuration.confirm(definition())

    #expect(model.configuration.saveCustomAgent(definition(name: "Renamed")).isEmpty)
    try await model.run(try task())
    #expect(processes.commands.count == 1)

    for edit in [
      definition(name: "Renamed", arguments: ["--", "{prompt}"]),
      definition(name: "Renamed", arguments: ["--title={ticket.title}", "--", "{prompt}", "--x"]),
    ] {
      model.configuration.confirm(definition(name: "Renamed"))
      #expect(model.configuration.saveCustomAgent(edit).isEmpty)
      let run = Task { [task = try task()] in try await model.run(task) }
      try await waitUntil { model.nextApproval != nil }
      #expect(processes.commands.count == 1)
      try answer("deny")
      await #expect(throws: AgentError.notConfirmed) { try await run.value }
      model.dismiss(try #require(model.runs.first?.id))
    }
    // Moving the program is an edit too.
    var moved = definition(name: "Renamed")
    moved.executable = folder.path("bin/other")
    model.configuration.confirm(definition(name: "Renamed"))
    #expect(model.configuration.saveCustomAgent(moved).isEmpty)
    #expect(!model.configuration.isConfirmed(moved))
  }

  @Test func hostileTicketTextIsWrittenOutInTheConfirmation() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes, definition: definition())
    let hostile = "\u{202E}gpj.exe\n--dangerous\u{1B}[2J$(id)\0"
    let run = Task { [task = try task(title: hostile)] in try await model.run(task) }
    try await waitUntil { model.nextApproval != nil }
    let details = try #require(model.nextApproval).request.details
    #expect(details.contains(#"\u{202E}gpj.exe\n--dangerous\u{1B}[2J$(id)"#))
    #expect(!details.unicodeScalars.contains("\u{202E}"))
    #expect(!details.contains("\n--dangerous"))
    #expect(!details.contains("\0"))
    try answer("deny")
    _ = try? await run.value
    #expect(processes.commands.isEmpty)
  }

  // MARK: Refused before anything is shown

  @Test func refusesWithoutARecordOrAQuestion() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes)
    model.configuration.confirm(definition())

    // Missing program.
    var gone = definition()
    gone.executable = folder.path("bin/gone")
    #expect(model.configuration.saveCustomAgent(gone).isEmpty)
    await #expect(throws: (any Error).self) { try await model.run(try task()) }

    // A definition that was edited by hand and never passed the editor.
    model.configuration.customAgents = [
      CustomAgentDefinition(
        id: "mine", name: "Bad", executable: tool, arguments: ["{prompt}"])
    ]
    do {
      try await model.run(try task())
      Issue.record("Expected a refusal")
    } catch {
      #expect(error.userMessage.contains("starts with ticket text"))
    }

    // Ticket placeholders without a ticket.
    #expect(model.configuration.saveCustomAgent(definition()).isEmpty)
    await #expect(throws: AgentError.missingTicket) {
      try await model.run(try task(hasTicket: false))
    }
    await #expect(throws: AgentError.unknownRunner("nope")) {
      try await model.run(
        AgentTask(title: "x", runnerID: "nope", prompt: "p", directory: folder.url))
    }
    #expect(model.runs.isEmpty)
    #expect(processes.commands.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(model.nextApproval == nil)
  }

  @Test func theMissingProgramIsReportedInWords() async throws {
    let model = try start(ScriptedProcesses())
    var gone = definition()
    gone.executable = folder.path("bin/gone")
    model.configuration.saveCustomAgent(gone)
    do {
      try await model.run(try task())
      Issue.record("Expected a refusal")
    } catch let error as AgentError {
      #expect(error.description.contains("was not found"))
    }
  }

  // MARK: Where the ticket text goes

  @Test func ticketTextReachesOnlyTheArgumentsOfTheChosenProgram() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes, definition: definition())
    model.configuration.confirm(definition())
    try await model.run(try task())
    let command = try #require(processes.commands.first)
    #expect(command.arguments.joined().contains(marker))
    #expect(!command.environment.values.joined().contains(marker))
    #expect(!command.executable.path(percentEncoded: false).contains(marker))
    #expect(command.directory == folder.url)
    #expect(processes.input.isEmpty, "A custom agent gets no standard input")
    let log = try #require(model.runs.first).log.map(\.text).joined()
    #expect(!log.contains(marker))
  }

  // MARK: Teardown

  @Test func cancellingWhileWaitingForApprovalStartsNothing() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes, definition: definition())
    let run = Task { [task = try task()] in try await model.run(task) }
    try await waitUntil { model.nextApproval != nil }
    model.cancel(try #require(model.runs.first?.id))
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(model.runs.first?.status == .cancelled)
    #expect(model.nextApproval == nil)
    #expect(processes.commands.isEmpty)
    #expect(!model.configuration.isConfirmed(definition()))
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func disablingWhileWaitingForApprovalLeavesNothingBehind() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try start(processes, definition: definition())
    let agentTask = try task()
    let run = Task { try await model.run(agentTask) }
    try await waitUntil { model.nextApproval != nil }
    hub.plugins.setEnabled(false, for: id)
    #expect(devHub.agents == nil)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(processes.commands.isEmpty)
  }

  @Test func disablingWhileRunningStopsTheProgram() async throws {
    let processes = AgentTemplateHangingProcesses()
    let model = try start(processes, definition: definition())
    model.configuration.confirm(definition())
    let agentTask = try task()
    let run = Task { try await model.run(agentTask) }
    try await waitUntil { processes.commands.count == 1 }
    hub.plugins.setEnabled(false, for: id)
    await #expect(throws: CancellationError.self) { try await run.value }
    try await waitUntil { processes.isTerminated }
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
  }

  @Test func stoppingARunningProgramFromThePaletteWorks() async throws {
    let processes = AgentTemplateHangingProcesses()
    let model = try start(processes, definition: definition())
    model.configuration.confirm(definition())
    let agentTask = try task()
    let run = Task { try await model.run(agentTask) }
    try await waitUntil { processes.commands.count == 1 }
    let stop = try #require(hub.commands.search("").first { $0.id.key.hasPrefix("stop.") })
    #expect(hub.commands.perform(stop.id))
    await #expect(throws: CancellationError.self) { try await run.value }
    try await waitUntil { processes.isTerminated }
    #expect(model.runs.first?.status == .cancelled)
  }

  @Test func theSavedConfigurationSurvivesARestart() throws {
    let model = try start(ScriptedProcesses(), definition: definition())
    model.configuration.confirm(definition())
    let data = try JSONEncoder().encode(model.configuration)
    let restored = try JSONDecoder().decode(AgentsConfiguration.self, from: data)
    #expect(restored.customAgents == [definition()])
    #expect(restored.isConfirmed(definition()))
    #expect(!restored.isConfirmed(definition(arguments: ["--", "{prompt}"])))
  }
}
