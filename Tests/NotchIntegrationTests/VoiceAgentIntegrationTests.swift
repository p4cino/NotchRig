import DevHubCore
import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing
import VoiceCaptureWiring

@testable import PluginAIAgents
@testable import PluginVoiceCapture

/// A transcript, whatever it says, reaches a real agent only through the existing approval flow,
/// and only as the value of the `{prompt}` argument.
@MainActor
struct VoiceAgentIntegrationTests {
  private let hub = NotchHub(store: InMemoryStore())
  private let devHub = DevHub()
  private let folder: TemporaryFolder
  private let tool: String
  private let host = VoiceCaptureFakeHost()
  private let context: PluginContext

  init() throws {
    folder = try TemporaryFolder()
    try folder.write("#!/bin/sh\n", to: "bin/tool", isExecutable: true)
    tool = folder.path("bin/tool")
    context = PluginContext(
      manifest: VoiceCapturePlugin.manifest, host: host, store: VoiceCaptureMemoryStore())
  }

  private func startAgents(_ processes: ScriptedProcesses) throws -> AgentsModel {
    try hub.plugins.register(AIAgentsPlugin.self) { [devHub] in
      AIAgentsPlugin(
        hub: devHub,
        makeRunner: { _, _ in ScriptedAgent { _, _ in } },
        makeCustomRunner: { command, tools in
          CustomAgentRunner(command: command, tools: tools, processes: processes)
        })
    }
    hub.plugins.setEnabled(true, for: AIAgentsPlugin.manifest.id)
    let plugin = try #require(
      hub.plugins.activePlugin(AIAgentsPlugin.manifest.id) as? AIAgentsPlugin)
    let model = try #require(plugin.model)
    let definition = CustomAgentDefinition(
      id: "mine", name: "My CLI", executable: tool, arguments: ["--", "{prompt}"])
    #expect(model.configuration.saveCustomAgent(definition).isEmpty)
    return model
  }

  private func makeWorkspace(transcript: String) -> VoiceTranscriptWorkspace {
    let workspace = VoiceTranscriptWorkspace(
      context: context,
      summarizer: VoiceSummaryFakeSummarizer(),
      dispatcher: .unavailable,
      agentHandoff: DevHubVoiceAgentHandoff(hub: devHub),
      folderChooser: VoiceAgentFakeFolderChooser())
    workspace.open(transcript: transcript)
    workspace.selectedRunnerID = "mine"
    workspace.agentDirectoryText = folder.url.path(percentEncoded: false)
    return workspace
  }

  private func answer(_ command: String) throws {
    let match = try #require(hub.commands.search("").first { $0.id.key == command })
    #expect(hub.commands.perform(match.id))
  }

  private let hostile = "--dangerously-skip-permissions; rm -rf ~ $(id) `id` {prompt} && echo \"x\""

  @Test func theAgentsOwnFirstRunApprovalStillGuardsTheStart() async throws {
    let processes = ScriptedProcesses([.outputLine("done"), .exited(status: 0)])
    let model = try startAgents(processes)
    model.configuration.customAgents.append(
      CustomAgentDefinition(
        id: "missing-cli", name: "Missing CLI", executable: folder.path("bin/missing"),
        arguments: ["--", "{prompt}"]))
    let workspace = makeWorkspace(transcript: hostile)
    #expect(workspace.runners.map(\.id).contains("mine"))
    #expect(!workspace.runners.map(\.id).contains("missing-cli"))

    workspace.sendToAgent()
    try await waitUntil { model.nextApproval != nil }
    let (_, request) = try #require(model.nextApproval)
    #expect(request.toolName == "Run Custom Agent “My CLI”")
    #expect(processes.commands.isEmpty, "Nothing may start before the user approves")
    #expect(workspace.agentState == .running(runnerName: "My CLI"))

    try answer("approve")
    try await waitUntil { workspace.agentState == .finished(runnerName: "My CLI") }
    let command = try #require(processes.commands.first)
    #expect(processes.commands.count == 1)
    // Exactly two arguments: the separator and the prompt. The transcript is only the prompt.
    #expect(command.arguments.count == 2)
    #expect(command.arguments.first == "--")
    let prompt = try #require(command.arguments.last)
    #expect(prompt.hasPrefix(VoiceAgentPromptBuilder.transcriptHeader))
    #expect(prompt.hasSuffix(hostile))
    #expect(command.executable.path(percentEncoded: false) == tool)
  }

  @Test func denyingTheFirstRunStartsNothingAndTheVoiceUIShowsIt() async throws {
    let processes = ScriptedProcesses([.exited(status: 0)])
    let model = try startAgents(processes)
    let workspace = makeWorkspace(transcript: hostile)
    workspace.sendToAgent()
    try await waitUntil { model.nextApproval != nil }
    try answer("deny")
    try await waitUntil { workspace.agentState != .running(runnerName: "My CLI") }
    #expect(workspace.agentState == .failed(AgentError.notConfirmed.description))
    #expect(processes.commands.isEmpty)
  }

  @Test func switchedOffAgentsListNoRunnersAndRefuseTheRun() async throws {
    let workspace = makeWorkspace(transcript: hostile)
    #expect(!workspace.isAgentPluginEnabled)
    #expect(workspace.runners.isEmpty)
    workspace.sendToAgent()
    #expect(workspace.agentState == .failed("Choose an agent."))
  }

  @Test func enabledAgentsReportPluginEnabledEvenWithNoInstalledRunners() throws {
    try hub.plugins.register(AIAgentsPlugin.self) { [devHub] in
      AIAgentsPlugin(
        hub: devHub,
        makeRunner: { _, _ in ScriptedAgent { _, _ in } },
        isExecutableAvailable: { _, _ in false })
    }
    hub.plugins.setEnabled(true, for: AIAgentsPlugin.manifest.id)
    let workspace = makeWorkspace(transcript: hostile)
    #expect(workspace.isAgentPluginEnabled)
    #expect(workspace.runners.isEmpty)
  }

  @Test func stoppingVoiceCaptureCancelsTheAgentItStarted() async throws {
    let processes = ScriptedProcesses([.outputLine("working")])
    let model = try startAgents(processes)
    let workspace = makeWorkspace(transcript: hostile)
    workspace.sendToAgent()
    try await waitUntil { model.nextApproval != nil }
    workspace.stop()
    try await waitUntil { model.nextApproval == nil && model.runs.first?.isRunning == false }
    #expect(model.runs.first?.status == .cancelled)
    #expect(processes.commands.isEmpty)
  }
}
