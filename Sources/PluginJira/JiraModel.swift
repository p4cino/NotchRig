import DevHubCore
import Foundation
import NotchPluginSDK
import Observation

/// The user's tickets and the settings of the **Run** button.
///
/// Loads only when the user opens the tab or asks for it; nothing polls in the background.
@Observable
@MainActor
final class JiraModel {
  enum LoadState: Hashable, Sendable {
    case idle
    case loading
    case loaded(at: Date)
    case failed(String)
  }

  enum JiraRunObstacle: Equatable, Sendable {
    case configure(plugin: PluginID, projectPrefix: String? = nil, message: String)
    case busy(String)

    var message: String {
      switch self {
      case .configure(_, _, let message), .busy(let message): message
      }
    }

    var isConfiguration: Bool {
      if case .configure = self { true } else { false }
    }

    var isBusy: Bool {
      if case .busy = self { true } else { false }
    }
  }

  static let configurationKey = "configuration"
  static let worktreesPluginID = PluginID(DevHubPluginIDs.worktreeOpenSpec)
  static let agentsPluginID = PluginID(DevHubPluginIDs.aiAgents)
  private static let freshness: TimeInterval = 5 * 60

  private(set) var tickets: [JiraTicket] = []
  private(set) var state = LoadState.idle
  /// Tickets whose details are being loaded for a run.
  private(set) var preparing: Set<IssueKey> = []
  /// Result of the last action that failed, or feedback from Settings.
  private(set) var notice: String?
  var configuration: JiraConfiguration {
    didSet {
      guard configuration != oldValue else { return }
      saveConfiguration()
      if configuration.account != oldValue.account {
        forgetAccount()
      }
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let hub: DevHub
  @ObservationIgnored private let keychain: any KeychainStore
  @ObservationIgnored private let http: any HTTPClient
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var keychainTask: Task<Void, Never>?
  @ObservationIgnored private var credentialGeneration: UInt64 = 0
  /// Avoids a Keychain request, and possibly a prompt, for every call.
  @ObservationIgnored private var cachedToken: String?

  init(
    context: PluginContext, hub: DevHub, keychain: any KeychainStore, http: any HTTPClient
  ) {
    self.context = context
    self.hub = hub
    self.keychain = keychain
    self.http = http
    configuration = context.preference(forKey: Self.configurationKey) ?? JiraConfiguration()
    context.setCommands([
      PluginCommand(
        key: "refresh", title: L10n.string("Refresh Jira Tickets"), keywords: ["issues", "reload"],
        systemImage: "arrow.clockwise"
      ) { [weak self] in self?.refresh() }
    ])
  }

  // MARK: Tickets

  /// Loads the list when the tab appears, unless it is recent or not configured yet.
  func refreshIfNeeded() {
    hub.agents?.refreshRunners()
    guard configuration.account != nil else { return }
    switch state {
    case .loading, .failed: return
    case .loaded(let date) where Date().timeIntervalSince(date) < Self.freshness: return
    case .idle, .loaded: refresh()
    }
  }

  /// Releases what the host cannot see. `context.run` cancels the tasks, but the cached API token
  /// is this model's own and would otherwise stay in memory after the plugin is disabled.
  func stop() {
    refreshTask?.cancel()
    refreshTask = nil
    keychainTask?.cancel()
    keychainTask = nil
    cachedToken = nil
    tickets = []
    state = .idle
  }

  func refresh() {
    hub.agents?.refreshRunners()
    refreshTask?.cancel()
    state = .loading
    let jql = configuration.effectiveJQL
    refreshTask = context.run { [weak self] in
      do {
        guard let client = try await self?.makeClient() else { return }
        let tickets = try await client.search(jql: jql)
        try Task.checkCancellation()
        self?.tickets = tickets
        self?.state = .loaded(at: Date())
      } catch {
        // A newer refresh owns the state now.
        guard !Task.isCancelled else { return }
        self?.state = .failed(error.userMessage)
      }
    }
  }

  func browseURL(for key: IssueKey) -> URL? {
    configuration.account?.browseURL(for: key)
  }

  // MARK: Running

  var runners: [RunnerDescriptor] { hub.agents?.runners ?? [] }

  /// The user's choice, or the first runner while that one is unavailable.
  var selectedRunner: RunnerDescriptor? {
    runners.first { $0.id == configuration.runnerID } ?? runners.first
  }

  /// Structured reason the ticket cannot be run now, including which plugin settings to open when
  /// the obstacle is missing configuration.
  func runObstacle(to key: IssueKey) -> JiraRunObstacle? {
    guard let workspaces = hub.workspaces else {
      return .configure(
        plugin: Self.worktreesPluginID,
        projectPrefix: key.projectPrefix,
        message: L10n.string("Turn on Worktrees & OpenSpec in Settings › Plugins.")
      )
    }
    if preparing.contains(key) {
      return .busy(L10n.string("Loading the ticket…"))
    }
    if let obstacle = workspaces.obstacle(to: key) {
      switch obstacle.kind {
      case .workspaceConfiguration(let prefix):
        return .configure(
          plugin: Self.worktreesPluginID,
          projectPrefix: prefix,
          message: obstacle.message
        )
      case .agentsConfiguration:
        return .configure(
          plugin: Self.agentsPluginID,
          message: obstacle.message
        )
      case .busy:
        return .busy(obstacle.message)
      }
    }
    guard hub.agents != nil else {
      return .configure(
        plugin: Self.agentsPluginID,
        message: L10n.string("Turn on AI Agents in Settings › Plugins.")
      )
    }
    guard selectedRunner != nil else {
      return .configure(
        plugin: Self.agentsPluginID,
        message: L10n.string("No installed AI agent CLI found.")
      )
    }
    return nil
  }

  /// Why the ticket cannot be run now, or `nil` if it can.
  func obstacle(to key: IssueKey) -> String? {
    runObstacle(to: key)?.message
  }

  func status(of ticket: JiraTicket) -> String {
    hub.workspaces?.status(of: ticket.key) ?? ticket.status
  }

  /// Loads the whole ticket and hands it to the workspace plugin, or opens the relevant plugin
  /// settings section when setup is missing.
  func run(_ ticket: JiraTicket) {
    hub.agents?.refreshRunners()
    let key = ticket.key
    if let obstacle = runObstacle(to: key) {
      if case .configure(let target, let prefix, let message) = obstacle {
        if let prefix {
          hub.focusWorkspaceProject(prefix)
        }
        context.openPluginSettings(for: target, reason: message)
      }
      return
    }
    guard let runner = selectedRunner else { return }
    let mode = configuration.mode
    let transitionName = configuration.transitionName.trimmingCharacters(
      in: .whitespacesAndNewlines)
    let transition =
      configuration.transitionsOnRun && !transitionName.isEmpty
      ? transitionName : nil
    notice = nil
    preparing.insert(key)
    context.run { [weak self] in
      defer { self?.preparing.remove(key) }
      do {
        guard let client = try await self?.makeClient() else { return }
        let item = try await client.workItem(for: key)
        try Task.checkCancellation()
        guard let self, let workspaces = hub.workspaces else { return }
        if let obstacle = workspaces.obstacle(to: key) {
          notice = "\(key): \(obstacle.message)"
          return
        }
        workspaces.start(WorkRequest(item: item, mode: mode, runner: runner))
        if let transition {
          try await client.transition(key, to: transition)
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.notice = "\(key): \(error.userMessage)"
      }
    }
  }

  // MARK: Credentials

  func saveToken(_ token: String) {
    let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty else { return }
    updateKeychain(notice: L10n.string("The token is saved in the Keychain.")) { keychain, item in
      try await keychain.setSecret(token, for: item)
    }
  }

  func removeToken() {
    updateKeychain(notice: L10n.string("The token is removed.")) { keychain, item in
      try await keychain.removeSecret(for: item)
    }
  }

  private func updateKeychain(
    notice success: String,
    _ update: @escaping @Sendable (any KeychainStore, KeychainItem) async throws -> Void
  ) {
    guard let item = configuration.account?.keychainItem else {
      notice = JiraError.notConfigured.description
      return
    }
    let previous = keychainTask
    previous?.cancel()
    forgetAccount()
    keychainTask = context.run { [weak self, context, keychain] in
      await previous?.value
      guard !Task.isCancelled else { return }
      do {
        _ = try await context.requestAccess(to: .keychain) {
          try await update(keychain, item)
          return true
        }
        guard !Task.isCancelled else { return }
        self?.credentialGeneration &+= 1
        self?.cachedToken = nil
        self?.notice = success
      } catch {
        guard !Task.isCancelled else { return }
        self?.notice = error.userMessage
      }
    }
  }

  private func makeClient() async throws -> JiraClient {
    guard let account = configuration.account else { throw JiraError.notConfigured }
    if let cachedToken {
      return JiraClient(account: account, token: cachedToken, http: http)
    }
    let generation = credentialGeneration
    var token: String?
    _ = try await context.requestAccess(to: .keychain) { [keychain] in
      token = try await keychain.secret(for: account.keychainItem)
      return token != nil
    }
    guard let token, !token.isEmpty else { throw JiraError.missingToken }
    // The account or token may have changed while macOS was asking for permission.
    if configuration.account == account, credentialGeneration == generation {
      cachedToken = token
    }
    return JiraClient(account: account, token: token, http: http)
  }

  private func forgetAccount() {
    refreshTask?.cancel()
    credentialGeneration &+= 1
    cachedToken = nil
    tickets = []
    state = .idle
    notice = nil
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("JiraConfiguration must always be encodable: \(error)")
    }
  }
}
