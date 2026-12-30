import DevHubCore
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Gives every ticket its own `git worktree` and drives OpenSpec in it.
public final class WorktreeOpenSpecPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID(DevHubPluginIDs.worktreeOpenSpec),
    name: L10n.string("Worktrees & OpenSpec"),
    shortName: L10n.string("Worktrees"),
    summary: L10n.string("An isolated worktree and an OpenSpec proposal for every ticket."),
    category: .developer,
    systemImage: "arrow.triangle.branch",
    isEnabledByDefault: false,
    tabGroup: .devHub
  )

  private(set) var model: WorkspaceModel?
  private let hub: DevHub
  private let processes: any ProcessRunning
  private let tools: ToolEnvironment?

  public convenience init(hub: DevHub) {
    self.init(hub: hub, processes: ProcessRunner())
  }

  init(hub: DevHub, processes: any ProcessRunning, tools: ToolEnvironment? = nil) {
    self.hub = hub
    self.processes = processes
    self.tools = tools
  }

  public func start(context: PluginContext) {
    let model = WorkspaceModel(context: context, hub: hub, processes: processes, tools: tools)
    self.model = model
    hub.connect(workspaces: model)
  }

  public func stop() {
    hub.disconnectWorkspaces()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(WorkspacesView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(WorkspaceSettingsView(model: $0)) }
    }
  #endif
}
