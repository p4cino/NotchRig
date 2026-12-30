import DevHubCore
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Runs AI agent CLIs and shows their progress, logs and approval requests.
public final class AIAgentsPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID(DevHubPluginIDs.aiAgents),
    name: L10n.string("AI Agents"),
    shortName: L10n.string("Agents"),
    summary: L10n.string(
      "Claude Code, Cursor, Antigravity, Codex and your own CLIs with live progress, Approve and Deny."
    ),
    category: .developer,
    systemImage: "sparkles",
    isEnabledByDefault: false,
    tabGroup: .devHub
  )

  private(set) var model: AgentsModel?
  private let hub: DevHub
  private let makeRunner: AgentsModel.MakeRunner
  private let makeCustomRunner: AgentsModel.MakeCustomRunner
  private let isExecutableAvailable: AgentsModel.IsExecutableAvailable

  public convenience init(hub: DevHub) {
    self.init(hub: hub) { template, tools in
      CLIAgentRunner(template: template, tools: tools, processes: ProcessRunner())
    }
  }

  init(
    hub: DevHub, makeRunner: @escaping AgentsModel.MakeRunner,
    makeCustomRunner: @escaping AgentsModel.MakeCustomRunner = AgentsModel.defaultCustomRunner,
    isExecutableAvailable: @escaping AgentsModel.IsExecutableAvailable =
      AgentsModel.defaultIsExecutableAvailable
  ) {
    self.hub = hub
    self.makeRunner = makeRunner
    self.makeCustomRunner = makeCustomRunner
    self.isExecutableAvailable = isExecutableAvailable
  }

  public func start(context: PluginContext) {
    let model = AgentsModel(
      context: context, makeRunner: makeRunner, makeCustomRunner: makeCustomRunner,
      isExecutableAvailable: isExecutableAvailable)
    self.model = model
    hub.connect(agents: model)
  }

  public func stop() {
    hub.disconnectAgents()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(AgentsView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(AgentsSettingsView(model: $0)) }
    }
  #endif
}
