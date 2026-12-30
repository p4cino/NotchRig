import DevHubCore
import Foundation
import NotchPluginSDK
import Observation

/// The user's pull requests and the polling that keeps them current.
///
/// Polling exists only while a token is saved and the plugin is enabled. It is one task that sleeps
/// between polls, started from `context.run`, so disabling the plugin cancels it and nothing can
/// make a request afterwards.
@Observable
@MainActor
final class PRMonitorModel {
  enum LoadState: Hashable, Sendable {
    case idle
    case loading
    case loaded(at: Date)
    case failed(String)
  }

  typealias ProviderFactory =
    @Sendable (_ token: String, _ options: PRFetchOptions) ->
    any PullRequestProvider
  typealias URLOpener = @MainActor (URL) -> Void

  static let configurationKey = "configuration"
  static let seenKey = "seen-reviews"
  static let keychainItem = KeychainItem(
    service: "dev.notchrig.gitprmonitor", account: "github.com")
  static let gitlabKeychainItem = KeychainItem(
    service: "dev.notchrig.gitprmonitor.gitlab", account: "gitlab")

  static func keychainItem(for provider: PRProviderKind) -> KeychainItem {
    switch provider {
    case .github: keychainItem
    case .gitlab: gitlabKeychainItem
    }
  }
  /// Settings edits take effect after this pause, so typing does not cause a request per key.
  static let editDebounce: TimeInterval = 2

  private(set) var snapshot: PullRequestSnapshot?
  private(set) var state = LoadState.idle
  /// Feedback from Settings or from a command.
  private(set) var notice: String?
  /// Review requests the user has not seen in the expanded notch yet.
  private(set) var unreadReviewIDs: Set<String> = []
  var configuration: PRMonitorConfiguration {
    didSet { configurationChanged(from: oldValue) }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let keychain: any KeychainStore
  @ObservationIgnored private let makeProvider: ProviderFactory
  @ObservationIgnored private let clock: PollClock
  @ObservationIgnored private let opener: URLOpener
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var keychainTask: Task<Void, Never>?
  @ObservationIgnored private var pollGeneration: UInt64 = 0
  @ObservationIgnored private var consecutiveFailures = 0
  @ObservationIgnored private var credentialGeneration: UInt64 = 0
  /// Avoids a Keychain request, and possibly a prompt, for every poll.
  @ObservationIgnored private var cachedToken: String?
  @ObservationIgnored private var cachedProvider: (any PullRequestProvider)?
  @ObservationIgnored private var seenReviewIDs: Set<String>

  init(
    context: PluginContext,
    keychain: any KeychainStore,
    makeProvider: @escaping ProviderFactory,
    clock: PollClock,
    opener: @escaping URLOpener
  ) {
    self.context = context
    self.keychain = keychain
    self.makeProvider = makeProvider
    self.clock = clock
    self.opener = opener
    configuration = context.preference(forKey: Self.configurationKey) ?? PRMonitorConfiguration()
    let seen: [String] = context.preference(forKey: Self.seenKey) ?? []
    seenReviewIDs = Set(seen)
  }

  var isPolling: Bool { pollTask != nil }

  // MARK: Lifecycle

  /// Registers the commands and, if the user connected a token earlier, starts polling.
  ///
  /// Nothing here touches the Keychain or the network unless the user connected before.
  func begin() {
    context.setCommands([
      PluginCommand(
        key: "refresh", title: L10n.string("Refresh Pull Requests"),
        keywords: ["github", "gitlab", "ci", "checks"],
        systemImage: "arrow.clockwise"
      ) { [weak self] in self?.refresh() },
      PluginCommand(
        key: PRActivityPlanner.openFailingCommandKey,
        title: L10n.string("Open Pull Request With Failing CI"),
        keywords: ["github", "gitlab", "checks", "failed"], systemImage: "xmark.octagon"
      ) { [weak self] in self?.openFailing() },
      PluginCommand(
        key: PRActivityPlanner.openReviewCommandKey, title: L10n.string("Open Requested Review"),
        keywords: ["github", "gitlab", "review"], systemImage: "eye"
      ) { [weak self] in self?.openUnreadReview() },
    ])
    if configuration.isConnected {
      startPolling()
    }
  }

  /// Cancels everything the host cannot see. The context is still valid here.
  func shutDown() {
    pollTask?.cancel()
    pollTask = nil
    keychainTask?.cancel()
    keychainTask = nil
    credentialGeneration &+= 1
    cachedToken = nil
    cachedProvider = nil
    for key in PRActivityPlanner.allKeys {
      context.endActivity(key: key)
    }
  }

  // MARK: Polling

  /// Polls now, unless a poll is already running.
  func refresh() {
    guard configuration.isConnected else {
      notice = PRMonitorError.missingToken.description(for: configuration.provider)
      return
    }
    guard state != .loading else { return }
    notice = nil
    startPolling()
  }

  private func startPolling(after delay: TimeInterval = 0) {
    pollTask?.cancel()
    pollTask = nil
    guard configuration.isConnected else { return }
    consecutiveFailures = 0
    pollGeneration &+= 1
    let generation = pollGeneration
    let clock = clock
    pollTask = context.run { [weak self] in
      if delay > 0, (try? await clock.sleep(delay)) == nil {
        self?.pollLoopEnded(generation)
        return
      }
      while !Task.isCancelled {
        // `nil` means the model is gone, or that retrying cannot help until the user acts.
        guard let wait = await self?.pollOnce() else { break }
        if (try? await clock.sleep(wait)) == nil { break }
      }
      self?.pollLoopEnded(generation)
    }
  }

  /// A loop that ends by itself (rejected token) must not leave `isPolling` set. A loop that was
  /// replaced belongs to an older generation and leaves its successor alone.
  private func pollLoopEnded(_ generation: UInt64) {
    if generation == pollGeneration {
      pollTask = nil
    }
  }

  private func stopPolling() {
    pollTask?.cancel()
    pollTask = nil
  }

  /// Returns the seconds to wait, or `nil` to stop polling.
  private func pollOnce() async -> TimeInterval? {
    if configuration.provider == .gitlab, configuration.validatedGitLabBaseURL == nil {
      return handleFailure(PRMonitorError.invalidBaseURL)
    }
    if !configuration.invalidRepositoryEntries.isEmpty, configuration.repositoryList.isEmpty {
      // An empty list means "all repositories", which is not what a mistyped one asked for.
      return handleFailure(PRMonitorError.invalidRepositories)
    }
    state = .loading
    do {
      let provider = try await currentProvider()
      let snapshot = try await provider.fetchSnapshot(now: clock.now())
      try Task.checkCancellation()
      consecutiveFailures = 0
      apply(snapshot)
      state = .loaded(at: clock.now())
      return PollSchedule.delay(
        after: .success(snapshot.rateLimit), interval: configuration.interval, now: clock.now())
    } catch is CancellationError {
      return nil
    } catch PluginContextError.inactive {
      return nil
    } catch {
      // A newer poll owns the state now.
      guard !Task.isCancelled else { return nil }
      return handleFailure(error)
    }
  }

  private func handleFailure(_ error: any Error) -> TimeInterval? {
    let failure = error as? PRMonitorError ?? .network
    consecutiveFailures += 1
    state = .failed(
      (error as? PRMonitorError)?.description(for: configuration.provider)
        ?? (error as? any UserFacingError)?.description
        ?? failure.description(for: configuration.provider))
    switch failure {
    case .unauthorized, .missingToken, .keychain:
      // Whatever was shown belongs to a token that no longer works.
      cachedProvider = nil
      cachedToken = nil
      clearData()
    default: break
    }
    return PollSchedule.delay(
      after: .failure(failure, consecutiveFailures: consecutiveFailures),
      interval: configuration.interval, now: clock.now())
  }

  private func apply(_ snapshot: PullRequestSnapshot) {
    self.snapshot = snapshot
    let current = Set(snapshot.reviewRequests.map(\.id))
    // A request that disappears and returns is new again.
    seenReviewIDs.formIntersection(current)
    unreadReviewIDs = current.subtracting(seenReviewIDs)
    persistSeen()
    publishActivities()
  }

  private func clearData() {
    snapshot = nil
    unreadReviewIDs = []
    for key in PRActivityPlanner.allKeys {
      context.endActivity(key: key)
    }
  }

  // MARK: Review requests

  /// Called when the user looks at the list.
  func markReviewsSeen() {
    guard let snapshot, !unreadReviewIDs.isEmpty else { return }
    seenReviewIDs.formUnion(snapshot.reviewRequests.map(\.id))
    unreadReviewIDs = []
    persistSeen()
    publishActivities()
  }

  private func publishActivities() {
    guard let snapshot, configuration.isConnected else { return }
    let activities = PRActivityPlanner.activities(
      for: snapshot, unreadReviewIDs: unreadReviewIDs)
    let published = Set(activities.map(\.key))
    for key in PRActivityPlanner.allKeys where !published.contains(key) {
      context.endActivity(key: key)
    }
    for activity in activities {
      context.publish(activity)
    }
  }

  // MARK: Opening

  func open(_ pullRequest: PullRequest) {
    // Links from the network are checked again before opening.
    switch configuration.provider {
    case .github:
      guard let components = URLComponents(url: pullRequest.url, resolvingAgainstBaseURL: false),
        components.scheme?.lowercased() == "https",
        components.host?.lowercased() == "github.com",
        components.user == nil,
        components.password == nil,
        components.port == nil
      else { return }
    case .gitlab:
      guard let baseURL = configuration.validatedGitLabBaseURL,
        GitLabParser.isTrustedURL(pullRequest.url, matching: baseURL)
      else { return }
    }
    opener(pullRequest.url)
  }

  func openFailing() {
    guard
      let pullRequest = snapshot?.authored.first(where: { $0.ci == .failing && !$0.isDraft })
    else { return }
    open(pullRequest)
  }

  func openUnreadReview() {
    guard
      let pullRequest = snapshot?.reviewRequests.first(where: { unreadReviewIDs.contains($0.id) })
    else { return }
    open(pullRequest)
  }

  // MARK: Credentials

  func saveToken(_ token: String) {
    let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty else { return }
    // Header values may not contain spaces or control characters. This also rejects a pasted
    // `Authorization: Bearer …` line, which would otherwise fail with a confusing error.
    guard token.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
      notice = L10n.format("That does not look like a %@ token.", configuration.provider.title)
      return
    }
    updateKeychain(notice: L10n.string("The token is saved in the Keychain."), connects: true) {
      keychain, item in
      try await keychain.setSecret(token, for: item)
    }
  }

  func removeToken() {
    updateKeychain(notice: L10n.string("The token is removed."), connects: false) {
      keychain, item in
      try await keychain.removeSecret(for: item)
    }
  }

  private func updateKeychain(
    notice success: String,
    connects: Bool,
    _ update: @escaping @Sendable (any KeychainStore, KeychainItem) async throws -> Void
  ) {
    let previous = keychainTask
    previous?.cancel()
    stopPolling()
    forgetCredentials()
    let targetProvider = configuration.provider
    let item = Self.keychainItem(for: targetProvider)
    keychainTask = context.run { [weak self, context, keychain] in
      await previous?.value
      guard !Task.isCancelled else { return }
      do {
        _ = try await context.requestAccess(to: .keychain) {
          try await update(keychain, item)
          return true
        }
        guard !Task.isCancelled, let self, configuration.provider == targetProvider else { return }
        credentialGeneration &+= 1
        cachedToken = nil
        cachedProvider = nil
        notice = success
        let wasConnected = configuration.isConnected
        configuration.isConnected = connects
        // Saving a new token while connected changes nothing in the configuration.
        if connects, wasConnected { startPolling() }
      } catch {
        guard !Task.isCancelled, let self, configuration.provider == targetProvider else { return }
        notice = error.userMessage
        // The Keychain still holds whatever it held before, so keep watching with it.
        if configuration.isConnected { startPolling() }
      }
    }
  }

  private func currentProvider() async throws -> any PullRequestProvider {
    if let cachedProvider { return cachedProvider }
    let providerKind = configuration.provider
    let generation = credentialGeneration
    let token = try await currentToken()
    try Task.checkCancellation()
    let provider = makeProvider(token, configuration.fetchOptions)
    // The token or provider may have changed while the Keychain was being read.
    if credentialGeneration == generation, configuration.provider == providerKind {
      cachedProvider = provider
    }
    return provider
  }

  private func currentToken() async throws -> String {
    if let cachedToken { return cachedToken }
    let providerKind = configuration.provider
    let item = Self.keychainItem(for: providerKind)
    let generation = credentialGeneration
    var token: String?
    do {
      _ = try await context.requestAccess(to: .keychain) { [keychain] in
        token = try await keychain.secret(for: item)
        return token != nil
      }
    } catch is KeychainError {
      throw PRMonitorError.keychain
    }
    guard let token, !token.isEmpty else { throw PRMonitorError.missingToken }
    // The token or provider may have been replaced while macOS was asking for permission.
    if credentialGeneration == generation, configuration.provider == providerKind {
      cachedToken = token
    }
    return token
  }

  private func forgetCredentials() {
    credentialGeneration &+= 1
    cachedToken = nil
    cachedProvider = nil
  }

  // MARK: Persistence

  private func configurationChanged(from old: PRMonitorConfiguration) {
    guard configuration != old else { return }
    saveConfiguration()
    if configuration.provider != old.provider {
      stopPolling()
      keychainTask?.cancel()
      keychainTask = nil
      forgetCredentials()
      clearData()
      state = .idle
      consecutiveFailures = 0
      notice = nil
      if configuration.isConnected {
        startPolling()
      }
      return
    }
    if configuration.provider == .gitlab,
      configuration.validatedGitLabBaseURL != old.validatedGitLabBaseURL
    {
      stopPolling()
      keychainTask?.cancel()
      keychainTask = nil
      forgetCredentials()
      clearData()
      state = .idle
      consecutiveFailures = 0
      // Only a host that validates counts as a change. The field is edited one keystroke at a time,
      // and every intermediate value (`https://g`, or the field emptied before a paste) used to
      // disconnect the account and clear the persisted provider, so the user had to save the token
      // again.
      if old.isConnected, let oldURL = old.validatedGitLabBaseURL,
        let newURL = configuration.validatedGitLabBaseURL, oldURL != newURL
      {
        // Set notice after flipping `isConnected` so the connection branch leaves it intact.
        configuration.isConnected = false
        notice = L10n.string(
          "GitLab host changed. Save a token for this host in Settings › Plugins.")
        return
      }
      if configuration.isConnected {
        startPolling(after: Self.editDebounce)
      }
      return
    }
    if configuration.isConnected != old.isConnected {
      if configuration.isConnected {
        startPolling()
      } else {
        stopPolling()
        forgetCredentials()
        clearData()
        state = .idle
        consecutiveFailures = 0
      }
      return
    }
    guard configuration.isConnected else { return }
    if configuration.fetchOptions != old.fetchOptions {
      // The provider's cache belongs to one query.
      cachedProvider = nil
      startPolling(after: Self.editDebounce)
    } else if configuration.interval != old.interval {
      startPolling(after: Self.editDebounce)
    }
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("PRMonitorConfiguration must always be encodable: \(error)")
    }
  }

  private func persistSeen() {
    do {
      try context.setPreference(seenReviewIDs.sorted(), forKey: Self.seenKey)
    } catch PluginContextError.inactive {
    } catch {
      assertionFailure("Review identifiers must always be encodable: \(error)")
    }
  }
}
