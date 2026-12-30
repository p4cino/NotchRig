import DevHubCore
import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginJira

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@MainActor
private final class WorkspaceStub: WorkspaceService {
  var obstacle: WorkspaceObstacle?
  var focusedPrefixes: [String] = []
  var requests: [WorkRequest] = []

  func obstacle(to key: IssueKey) -> WorkspaceObstacle? { obstacle }
  func focusProjectConfiguration(for projectPrefix: String) {
    focusedPrefixes.append(projectPrefix)
  }
  func status(of key: IssueKey) -> String? { requests.isEmpty ? nil : "Proposing" }
  func start(_ request: WorkRequest) { requests.append(request) }
}

@MainActor
private final class AgentStub: AgentService {
  var runners = [
    RunnerDescriptor(id: "claude", name: "Claude Code"),
    RunnerDescriptor(id: "cursor", name: "Cursor CLI"),
  ]
  private(set) var refreshCount = 0

  func refreshRunners() { refreshCount += 1 }
  func run(_ task: AgentTask) async throws {}
}

@MainActor
struct JiraPluginTests {
  private static let item = KeychainItem(
    service: "dev.notchhub.jira", account: "me@example.com@example.atlassian.net")

  private let store = InMemoryStore()
  private let hub: NotchHub
  private let devHub = DevHub()
  private let keychain = InMemoryKeychain([Self.item: "top-secret"])
  private let http = StubHTTPClient { request in
    switch request.url?.lastPathComponent {
    case "jql": .init(body: #"{"issues":[{"key":"APP-1","fields":{"summary":"Login"}}]}"#)
    case "comment": .init(body: #"{"comments":[]}"#)
    case "transitions" where request.httpMethod == "GET":
      .init(body: #"{"transitions":[{"id":"5","to":{"name":"In Progress"}}]}"#)
    case "transitions": .init(status: 204, body: "")
    default: .init(body: #"{"fields":{"summary":"Login"}}"#)
    }
  }
  private let id = JiraPlugin.manifest.id

  init() throws {
    hub = NotchHub(store: store)
    try hub.plugins.register(JiraPlugin.self) { [devHub, keychain, http] in
      JiraPlugin(hub: devHub, keychain: keychain, http: http)
    }
    hub.plugins.setEnabled(true, for: JiraPlugin.manifest.id)
  }

  private func activeModel(isConfigured: Bool = true) throws -> JiraModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? JiraPlugin)
    let model = try #require(plugin.model)
    if isConfigured {
      model.configuration.site = "example.atlassian.net"
      model.configuration.email = "me@example.com"
    }
    return model
  }

  private func loadedTicket(_ model: JiraModel) async throws -> JiraTicket {
    model.refresh()
    try await waitUntil { model.state != .loading }
    return try #require(model.tickets.first)
  }

  @Test func idlePluginTouchesNothing() async throws {
    #expect(!JiraPlugin.manifest.isEnabledByDefault)
    #expect(JiraPlugin.manifest.tabGroup == .devHub)
    #expect(JiraPlugin.manifest.permissions == [.keychain])
    try activeModel(isConfigured: false).refreshIfNeeded()
    await settle()
    #expect(await http.requests.isEmpty)
    #expect(await keychain.accessCount == 0)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func loadsTicketsOnceWhileFresh() async throws {
    let model = try activeModel()
    #expect(try await loadedTicket(model).summary == "Login")
    model.refreshIfNeeded()
    model.refresh()
    try await waitUntil { model.state != .loading }
    #expect(await http.requests.count == 2)
    #expect(await keychain.accessCount == 1)
  }

  @Test func explainsMissingSetup() async throws {
    let model = try activeModel(isConfigured: false)
    model.refresh()
    try await waitUntil { model.state != .loading }
    #expect(model.state == .failed(JiraError.notConfigured.description))
    model.configuration.site = "other.atlassian.net"
    model.configuration.email = "me@example.com"
    model.refresh()
    try await waitUntil { model.state != .loading }
    #expect(model.state == .failed(JiraError.missingToken.description))
    #expect(await http.requests.isEmpty)
  }

  @Test func tokenGoesOnlyToTheKeychain() async throws {
    let model = try activeModel()
    model.saveToken("  new-secret\n")
    try await waitUntil { await keychain.secrets[Self.item] == "new-secret" }
    model.configuration.mode = .proposeAndApply
    for data in store.storage.values {
      #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
    }
    #expect(model.notice?.contains("secret") != true)
    model.removeToken()
    try await waitUntil { await keychain.secrets.isEmpty }
  }

  @Test func rapidSaveThenRemoveLeavesKeychainEmpty() async throws {
    let model = try activeModel()
    model.saveToken("first-secret")
    model.removeToken()
    try await waitUntil { model.notice == "The token is removed." }
    #expect(await keychain.secrets.isEmpty)
  }

  @Test func changingTheAccountForgetsItsData() async throws {
    let model = try activeModel()
    _ = try await loadedTicket(model)
    model.configuration.email = "you@example.com"
    #expect(model.tickets.isEmpty)
    #expect(model.state == .idle)
  }

  @Test func explainsWhichPluginIsMissing() async throws {
    let model = try activeModel()
    let key = try issueKey("APP-1")
    #expect(model.obstacle(to: key)?.contains("Worktrees") == true)
    let workspaces = WorkspaceStub()
    devHub.connect(workspaces: workspaces)
    #expect(model.obstacle(to: key)?.contains("AI Agents") == true)
    let agents = AgentStub()
    agents.runners = []
    devHub.connect(agents: agents)
    #expect(model.obstacle(to: key) == "No installed AI agent CLI found.")
    agents.runners = [RunnerDescriptor(id: "claude", name: "Claude Code")]
    #expect(model.obstacle(to: key) == nil)
    workspaces.obstacle = WorkspaceObstacle(message: "Busy", kind: .busy)
    #expect(model.obstacle(to: key) == "Busy")
  }

  @Test func refreshesRunnersOnRefreshAndRefreshIfNeeded() throws {
    let agents = AgentStub()
    devHub.connect(agents: agents)
    let model = try activeModel(isConfigured: false)
    model.refreshIfNeeded()
    #expect(agents.refreshCount == 1)
    model.refresh()
    #expect(agents.refreshCount == 2)
  }

  @Test(arguments: [false, true])
  func runHandsOverTheTicket(transitions: Bool) async throws {
    let workspaces = WorkspaceStub()
    let agents = AgentStub()
    devHub.connect(workspaces: workspaces)
    devHub.connect(agents: agents)
    let model = try activeModel()
    let ticket = try await loadedTicket(model)
    model.configuration.mode = .proposeAndApply
    model.configuration.runnerID = "cursor"
    model.configuration.transitionsOnRun = transitions
    model.run(ticket)
    model.run(ticket)
    try await waitUntil { model.preparing.isEmpty }

    let request = try #require(workspaces.requests.first)
    #expect(workspaces.requests.count == 1)
    #expect(request.item.summary == "Login")
    #expect(request.mode == .proposeAndApply)
    #expect(request.runner.id == "cursor")
    #expect(model.status(of: ticket) == "Proposing")
    // A ticket is changed only after an explicit opt-in.
    let changes = await http.requests.filter {
      $0.httpMethod != "GET" && $0.url?.lastPathComponent != "jql"
    }
    #expect(changes.count == (transitions ? 1 : 0))
  }

  @Test func runDoesNotTransitionWhenAnObstacleAppearsDuringLoad() async throws {
    let workspaces = WorkspaceStub()
    devHub.connect(workspaces: workspaces)
    devHub.connect(agents: AgentStub())
    let model = try activeModel()
    let ticket = try await loadedTicket(model)
    model.configuration.transitionsOnRun = true
    model.run(ticket)
    workspaces.obstacle = WorkspaceObstacle(
      message: "Another worktree is being prepared.", kind: .busy)
    try await waitUntil { model.preparing.isEmpty }

    #expect(workspaces.requests.isEmpty)
    #expect(model.notice == "APP-1: Another worktree is being prepared.")
    let transitions = await http.requests.filter { $0.url?.lastPathComponent == "transitions" }
    #expect(transitions.isEmpty)
  }

  @Test func runOpensTargetSettingsWhenSetupIsMissing() async throws {
    var presented = 0
    hub.settingsPresenter = { presented += 1 }
    let model = try activeModel()
    let ticket = JiraTicket(key: try issueKey("DRES-42"), summary: "Fix", status: "To Do")

    // 1. Worktrees & OpenSpec disabled -> opens Worktrees settings & records pending prefix.
    hub.host.expand()
    model.run(ticket)
    #expect(presented == 1)
    #expect(hub.host.mode == .compact)
    #expect(hub.settingsNavigation.selectedTab == .plugins)
    #expect(
      hub.settingsNavigation.pendingPluginFocus?.pluginID == JiraModel.worktreesPluginID)
    #expect(
      hub.settingsNavigation.highlightedPlugin
        == HighlightedPluginSettings(
          pluginID: JiraModel.worktreesPluginID,
          reason: "Turn on Worktrees & OpenSpec in Settings › Plugins.",
          wasDisabledWhenFocused: !hub.plugins.isEnabled(JiraModel.worktreesPluginID)
        ))
    #expect(model.notice == nil)
    #expect(await http.requests.isEmpty)

    // Connecting Worktrees later delivers the deferred project prefix.
    let workspaces = WorkspaceStub()
    devHub.connect(workspaces: workspaces)
    #expect(workspaces.focusedPrefixes == ["DRES"])
    workspaces.focusedPrefixes.removeAll()

    // 2. AI Agents disabled -> opens AI Agents settings.
    model.run(ticket)
    #expect(presented == 2)
    #expect(
      hub.settingsNavigation.pendingPluginFocus?.pluginID == JiraModel.agentsPluginID)
    #expect(
      hub.settingsNavigation.highlightedPlugin
        == HighlightedPluginSettings(
          pluginID: JiraModel.agentsPluginID,
          reason: "Turn on AI Agents in Settings › Plugins.",
          wasDisabledWhenFocused: !hub.plugins.isEnabled(JiraModel.agentsPluginID)
        ))
    #expect(model.notice == nil)
    #expect(workspaces.focusedPrefixes.isEmpty)
    #expect(await http.requests.isEmpty)

    // 2b. AI Agents connected with no installed CLI -> refreshes runners and opens AI Agents
    // settings with CLI reason.
    let agents = AgentStub()
    agents.runners = []
    devHub.connect(agents: agents)
    model.run(ticket)
    #expect(agents.refreshCount == 1)
    #expect(presented == 3)
    #expect(hub.settingsNavigation.pendingPluginFocus?.pluginID == JiraModel.agentsPluginID)
    #expect(
      hub.settingsNavigation.highlightedPlugin
        == HighlightedPluginSettings(
          pluginID: JiraModel.agentsPluginID,
          reason: "No installed AI agent CLI found.",
          wasDisabledWhenFocused: !hub.plugins.isEnabled(JiraModel.agentsPluginID)
        ))
    #expect(model.notice == nil)
    #expect(workspaces.focusedPrefixes.isEmpty)
    #expect(await http.requests.isEmpty)

    // 3. Missing repository mapping -> focuses project prefix & opens Worktrees settings.
    agents.runners = [RunnerDescriptor(id: "claude", name: "Claude Code")]
    workspaces.obstacle = WorkspaceObstacle(
      message: "Connect DRES to a repository in Settings › Plugins.",
      kind: .workspaceConfiguration(projectPrefix: "DRES")
    )
    model.run(ticket)
    #expect(agents.refreshCount == 2)
    #expect(presented == 4)
    #expect(workspaces.focusedPrefixes == ["DRES"])
    #expect(
      hub.settingsNavigation.pendingPluginFocus?.pluginID == JiraModel.worktreesPluginID)
    #expect(hub.settingsNavigation.highlightedPlugin?.pluginID == JiraModel.worktreesPluginID)
    #expect(
      hub.settingsNavigation.highlightedPlugin?.reason
        == "Connect DRES to a repository in Settings › Plugins.")
    #expect(model.notice == nil)
    #expect(await http.requests.isEmpty)

    // 4. Busy obstacle -> does NOT open settings.
    workspaces.obstacle = WorkspaceObstacle(
      message: "DRES-42 is already running.", kind: .busy)
    model.run(ticket)
    #expect(agents.refreshCount == 3)
    #expect(presented == 4)
    #expect(model.notice == nil)
    #expect(await http.requests.isEmpty)
  }

  @Test func disablingLeavesNothingBehind() async throws {
    weak var model: JiraModel?
    model = try activeModel()
    model?.refresh()
    hub.plugins.setEnabled(false, for: id)
    await settle()
    #expect(model == nil)
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(hub.commands.search("").isEmpty)
  }
}
