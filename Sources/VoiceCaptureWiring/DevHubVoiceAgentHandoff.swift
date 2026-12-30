import DevHubCore
import Foundation
import PluginVoiceCapture

/// Lets Voice Capture hand a transcript to the agents without importing them.
///
/// It resolves `DevHub.agents` at the moment of each call, so a switched-off AI Agents plugin
/// answers `unavailable` and lists no runners. The agents run the task through their own entry
/// point, `AgentService.run`, so the first-run confirmation of a custom agent and every tool
/// approval apply as for any other task. The prompt travels only as `AgentTask.prompt`: the
/// agents place it in the `{prompt}` slot of their template and never in a shell command line.
@MainActor
public final class DevHubVoiceAgentHandoff: VoiceAgentHandoff {
  private let hub: DevHub

  public init(hub: DevHub) {
    self.hub = hub
  }

  public var isAgentPluginEnabled: Bool { hub.agents != nil }

  public var runners: [VoiceAgentRunner] {
    (hub.agents?.runners ?? []).map { VoiceAgentRunner(id: $0.id, name: $0.name) }
  }

  public func refreshRunners() {
    hub.agents?.refreshRunners()
  }

  public func run(_ request: VoiceAgentRequest) async throws(VoiceAgentHandoffError) {
    guard let agents = hub.agents else { throw .unavailable(pluginName: "AI Agents") }
    do {
      try await agents.run(
        AgentTask(
          title: request.title, runnerID: request.runnerID, prompt: request.prompt,
          directory: request.directory))
    } catch is CancellationError {
      throw .cancelled
    } catch {
      throw .failed(error.userMessage)
    }
  }
}
