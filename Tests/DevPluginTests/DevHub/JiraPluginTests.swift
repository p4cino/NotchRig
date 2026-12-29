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
  var obstacle: String?
  var requests: [WorkRequest] = []

  func obstacle(to key: IssueKey) -> String? { obstacle }
  func status(of key: IssueKey) -> String? { requests.isEmpty ? nil : "Proposing" }
  func start(_ request: WorkRequest) { requests.append(request) }
}

@MainActor
private final class AgentStub: AgentService {
  let runners = [
    RunnerDescriptor(id: "claude", name: "Claude Code"),
    RunnerDescriptor(id: "cursor", name: "Cursor CLI"),
  ]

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
    devHub.connect(agents: AgentStub())
    #expect(model.obstacle(to: key) == nil)
    workspaces.obstacle = "Busy"
    #expect(model.obstacle(to: key) == "Busy")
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
    workspaces.obstacle = "Another worktree is being prepared."
    try await waitUntil { model.preparing.isEmpty }

    #expect(workspaces.requests.isEmpty)
    #expect(model.notice == "APP-1: Another worktree is being prepared.")
    let transitions = await http.requests.filter { $0.url?.lastPathComponent == "transitions" }
    #expect(transitions.isEmpty)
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
