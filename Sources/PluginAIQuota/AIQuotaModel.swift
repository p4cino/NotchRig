import Foundation
import NotchPluginSDK
import Observation
import PluginKeychain

/// Usage of every configured provider, the warnings derived from it, and the polling behind both.
///
/// Polling exists only for providers the user enabled **and** configured, and only while the plugin
/// is on. Each such provider has one task that sleeps between polls, started from `context.run`, so
/// disabling the plugin cancels all of them and nothing can make a request afterwards.
@Observable
@MainActor
final class AIQuotaModel {
  enum Status: Hashable, Sendable {
    case idle
    case loading
    case loaded(at: Date)
    case failed(String)
  }

  /// What the model shows for one provider. A failed poll keeps the last reading, marked by its
  /// status, rather than blanking the provider.
  struct ProviderState: Hashable, Sendable {
    var status = Status.idle
    var reading: QuotaReading?
  }

  /// Builds the provider for the current settings, or `nil` when it cannot (missing setting).
  /// `credential` is `nil` for providers that need none.
  typealias ProviderFactory =
    @Sendable (
      _ provider: QuotaProviderID, _ configuration: AIQuotaConfiguration, _ credential: String?
    ) -> (any QuotaProvider)?

  static let configurationKey = "configuration"
  static let alertsKey = "alerts"
  static let refreshCommandKey = "refresh"
  /// Settings edits take effect after this pause, so typing does not cause a request per key.
  static let editDebounce: TimeInterval = 2

  /// Where a provider's secret lives. These service names belong to this plugin alone.
  nonisolated static func keychainItem(for provider: QuotaProviderID) -> KeychainItem? {
    switch provider {
    case .claude: KeychainItem(service: "dev.notchhub.aiquota.claude", account: "admin-key")
    case .copilot: KeychainItem(service: "dev.notchhub.aiquota.copilot", account: "token")
    case .codex, .cursor, .gemini: nil
    }
  }

  private(set) var states: [QuotaProviderID: ProviderState] = [:]
  /// Feedback from Settings or from a command.
  private(set) var notice: String?
  private(set) var alerts: AlertTracker
  var configuration: AIQuotaConfiguration {
    didSet { configurationChanged(from: oldValue) }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let keychain: any KeychainStore
  @ObservationIgnored private let makeProvider: ProviderFactory
  @ObservationIgnored private let clock: QuotaClock
  @ObservationIgnored private var pollTasks: [QuotaProviderID: Task<Void, Never>] = [:]
  /// Bumped whenever a provider's polling restarts or stops. Work that finishes under an older
  /// number belongs to a poll nobody waits for any more and is dropped.
  @ObservationIgnored private var generations: [QuotaProviderID: UInt64] = [:]
  @ObservationIgnored private var failures: [QuotaProviderID: Int] = [:]
  /// Providers hold their key, so keeping them avoids a Keychain request, and possibly a prompt,
  /// for every poll.
  @ObservationIgnored private var providers: [QuotaProviderID: any QuotaProvider] = [:]
  /// One chain per provider, so saving a key for one never cancels the work of another.
  @ObservationIgnored private var keychainTasks: [QuotaProviderID: Task<Void, Never>] = [:]
  /// A service that said "not before" is not asked sooner, whatever the user presses.
  @ObservationIgnored private var retryNotBefore: [QuotaProviderID: Date] = [:]
  @ObservationIgnored private var isShutDown = false
  /// The token and cost statistics. They have their own scan and their own switch.
  @ObservationIgnored let usage: AIUsageModel

  init(
    context: PluginContext,
    keychain: any KeychainStore,
    makeProvider: @escaping ProviderFactory,
    clock: QuotaClock,
    usageService: UsageService? = nil,
    usageCalendar: @escaping @Sendable () -> Calendar = { Calendar.autoupdatingCurrent }
  ) {
    self.context = context
    self.keychain = keychain
    self.makeProvider = makeProvider
    self.clock = clock
    let configuration: AIQuotaConfiguration =
      context.preference(forKey: Self.configurationKey) ?? AIQuotaConfiguration()
    self.configuration = configuration
    alerts = context.preference(forKey: Self.alertsKey) ?? AlertTracker()
    usage = AIUsageModel(
      context: context, service: usageService, settings: configuration.usage, clock: clock,
      calendar: usageCalendar)
  }

  func isPolling(_ provider: QuotaProviderID) -> Bool { pollTasks[provider] != nil }

  func state(of provider: QuotaProviderID) -> ProviderState { states[provider] ?? ProviderState() }

  // MARK: Lifecycle

  /// Registers the command and starts polling the providers the user configured earlier.
  ///
  /// Nothing here touches the Keychain, the network or a file unless the user set a provider up.
  func begin() {
    context.setCommands([
      PluginCommand(
        key: Self.refreshCommandKey, title: L10n.string("Refresh AI Quotas"),
        keywords: ["usage", "limit", "claude", "codex", "copilot", "cursor", "grok", "tokens"],
        systemImage: "arrow.clockwise"
      ) { [weak self] in self?.refresh() }
    ])
    for provider in configuration.readyProviders {
      startPolling(provider)
    }
  }

  /// Cancels everything the host cannot see. The context is still valid here.
  func shutDown() {
    isShutDown = true
    usage.shutDown()
    for provider in QuotaProviderID.allCases {
      generations[provider, default: 0] &+= 1
      pollTasks[provider]?.cancel()
    }
    pollTasks = [:]
    for task in keychainTasks.values { task.cancel() }
    keychainTasks = [:]
    providers = [:]
    context.endActivity(key: AIQuotaActivityPlanner.warningKey)
  }

  // MARK: Polling

  /// Polls every ready provider now, unless it is already polling or has asked to be left alone.
  func refresh() {
    guard !isShutDown else { return }
    let ready = configuration.readyProviders
    guard !ready.isEmpty else {
      notice = L10n.string("Enable and set up a provider in Settings › Plugins.")
      return
    }
    notice = nil
    let now = clock.now()
    for provider in ready where state(of: provider).status != .loading {
      if let until = retryNotBefore[provider], until > now {
        notice = L10n.format(
          "%1$@ is limiting requests. Notch Hub will ask again at %2$@.",
          provider.title,
          until.formatted(date: .omitted, time: .shortened))
        continue
      }
      startPolling(provider)
    }
  }

  private func startPolling(_ provider: QuotaProviderID, after delay: TimeInterval = 0) {
    stopPolling(provider)
    guard !isShutDown, configuration.readiness(of: provider) == .ready else { return }
    failures[provider] = 0
    let generation = generations[provider, default: 0]
    let clock = clock
    pollTasks[provider] = context.run { [weak self] in
      if delay > 0, (try? await clock.sleep(delay)) == nil {
        self?.pollLoopEnded(provider, generation)
        return
      }
      while !Task.isCancelled {
        // `nil` means the model is gone, or that retrying cannot help until the user acts.
        guard let wait = await self?.pollOnce(provider, generation) else { break }
        if (try? await clock.sleep(wait)) == nil { break }
      }
      self?.pollLoopEnded(provider, generation)
    }
  }

  /// A loop that ends by itself (rejected key) must not leave `isPolling` set. A loop that was
  /// replaced belongs to an older generation and leaves its successor alone.
  private func pollLoopEnded(_ provider: QuotaProviderID, _ generation: UInt64) {
    if generations[provider] == generation {
      pollTasks[provider] = nil
    }
  }

  private func stopPolling(_ provider: QuotaProviderID) {
    generations[provider, default: 0] &+= 1
    pollTasks[provider]?.cancel()
    pollTasks[provider] = nil
    // The request that was cancelled will never report back.
    if states[provider]?.status == .loading { states[provider]?.status = .idle }
  }

  private func isCurrent(_ provider: QuotaProviderID, _ generation: UInt64) -> Bool {
    !isShutDown && context.isActive && generations[provider] == generation
  }

  /// Returns the seconds to wait, or `nil` to stop polling this provider.
  private func pollOnce(_ provider: QuotaProviderID, _ generation: UInt64) async -> TimeInterval? {
    guard isCurrent(provider, generation) else { return nil }
    // However this poll was started, a rate limit that was announced still holds.
    if let until = retryNotBefore[provider] {
      let wait = until.timeIntervalSince(clock.now())
      if wait > 0 { return wait }
      retryNotBefore[provider] = nil
    }
    states[provider, default: ProviderState()].status = .loading
    do {
      let source = try await currentProvider(provider, generation)
      let reading = try await source.fetch(now: clock.now())
      try Task.checkCancellation()
      guard isCurrent(provider, generation) else { return nil }
      failures[provider] = 0
      retryNotBefore[provider] = nil
      apply(reading, from: provider)
      return QuotaPollSchedule.delay(
        after: .success, interval: interval(for: source), now: clock.now())
    } catch is CancellationError {
      return nil
    } catch PluginContextError.inactive {
      return nil
    } catch {
      // A newer poll owns the state now.
      guard !Task.isCancelled, isCurrent(provider, generation) else { return nil }
      return handleFailure(error, from: provider)
    }
  }

  private func interval(for provider: (any QuotaProvider)?) -> TimeInterval {
    max(configuration.interval, provider?.minimumInterval ?? 0)
  }

  private func handleFailure(_ error: any Error, from provider: QuotaProviderID) -> TimeInterval? {
    // Only the cases of `QuotaError` have text that is safe to show. Anything else might echo a
    // URL or a header.
    let failure = error as? QuotaError ?? .network
    failures[provider, default: 0] += 1
    states[provider, default: ProviderState()].status = .failed(failure.description)
    if case .rateLimited(let until) = failure {
      let now = clock.now()
      let end = until ?? now.addingTimeInterval(QuotaPollSchedule.unknownRateLimitWait)
      retryNotBefore[provider] = min(
        end, now.addingTimeInterval(QuotaPollSchedule.maximumRateLimitWait))
    }
    switch failure {
    case .unauthorized, .missingCredential, .keychain, .notConfigured:
      // Whatever was shown belongs to a key or a setting that no longer works.
      providers[provider] = nil
      clearData(of: provider)
    default:
      break
    }
    return QuotaPollSchedule.delay(
      after: .failure(failure, consecutiveFailures: failures[provider, default: 0]),
      interval: interval(for: providers[provider]), now: clock.now())
  }

  // MARK: Readings and warnings

  private func apply(_ reading: QuotaReading, from provider: QuotaProviderID) {
    states[provider] = ProviderState(status: .loaded(at: clock.now()), reading: reading)
    // Only a successful poll judges the numbers. A failed one says nothing about them, so it can
    // neither raise a warning nor clear one.
    let before = alerts
    alerts.evaluate(
      provider: provider, windows: reading.windows, threshold: configuration.warningThreshold)
    if alerts != before { persistAlerts() }
    publishActivity()
  }

  /// Called when the user leaves the tab, which counts as having seen the warnings.
  func acknowledgeAlerts() {
    guard !alerts.unacknowledgedKeys.isEmpty else { return }
    alerts.acknowledgeAll()
    persistAlerts()
    publishActivity()
  }

  func isRaised(_ provider: QuotaProviderID, window: String) -> Bool {
    alerts.isRaised(AlertKey(provider: provider, window: window))
  }

  private func reevaluateAlerts() {
    let before = alerts
    for (provider, state) in states {
      guard let reading = state.reading else { continue }
      alerts.evaluate(
        provider: provider, windows: reading.windows, threshold: configuration.warningThreshold)
    }
    if alerts != before { persistAlerts() }
    publishActivity()
  }

  private func clearData(of provider: QuotaProviderID) {
    states[provider]?.reading = nil
    let before = alerts
    alerts.forget(provider: provider)
    if alerts != before { persistAlerts() }
    publishActivity()
  }

  private func publishActivity() {
    guard !isShutDown else { return }
    let warnings = alerts.unacknowledgedKeys.compactMap { key -> AIQuotaActivityPlanner.Warning? in
      guard
        let window = states[key.provider]?.reading?.windows.first(where: { $0.id == key.window })
      else { return nil }
      return AIQuotaActivityPlanner.Warning(provider: key.provider, window: window)
    }
    if let activity = AIQuotaActivityPlanner.activity(for: warnings) {
      context.publish(activity)
    } else {
      context.endActivity(key: AIQuotaActivityPlanner.warningKey)
    }
  }

  // MARK: Credentials

  /// Returns whether the text was accepted for saving, so a form can keep what the user pasted
  /// when it was not.
  @discardableResult
  func saveCredential(_ secret: String, for provider: QuotaProviderID) -> Bool {
    let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let item = Self.keychainItem(for: provider), !secret.isEmpty else { return false }
    // Header values may not contain spaces or control characters. This also rejects a pasted
    // `Authorization: Bearer …` line, which would otherwise fail with a confusing error.
    guard secret.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
      notice = L10n.string("That does not look like a key.")
      return false
    }
    updateKeychain(
      provider, notice: L10n.string("The key is saved in the Keychain."), stores: true
    ) {
      keychain in
      try await keychain.setSecret(secret, for: item)
    }
    return true
  }

  func removeCredential(for provider: QuotaProviderID) {
    guard let item = Self.keychainItem(for: provider) else { return }
    updateKeychain(provider, notice: L10n.string("The key is removed."), stores: false) {
      keychain in
      try await keychain.removeSecret(for: item)
    }
  }

  private func hasCredential(_ provider: QuotaProviderID) -> Bool {
    switch provider {
    case .claude: configuration.claude.hasCredential
    case .copilot: configuration.copilot.hasCredential
    case .codex, .cursor, .gemini: false
    }
  }

  private func setHasCredential(_ value: Bool, for provider: QuotaProviderID) {
    switch provider {
    case .claude: configuration.claude.hasCredential = value
    case .copilot: configuration.copilot.hasCredential = value
    case .codex, .cursor, .gemini: break
    }
  }

  private func updateKeychain(
    _ provider: QuotaProviderID,
    notice success: String,
    stores: Bool,
    _ update: @escaping @Sendable (any KeychainStore) async throws -> Void
  ) {
    let previous = keychainTasks[provider]
    previous?.cancel()
    stopPolling(provider)
    providers[provider] = nil
    // A different key may not share the limit of the old one.
    retryNotBefore[provider] = nil
    keychainTasks[provider] = context.run { [weak self, context, keychain] in
      await previous?.value
      guard !Task.isCancelled else { return }
      do {
        _ = try await context.requestAccess(to: .keychain) {
          try await update(keychain)
          return true
        }
        guard !Task.isCancelled, let self, !isShutDown else { return }
        providers[provider] = nil
        notice = success
        let had = hasCredential(provider)
        setHasCredential(stores, for: provider)
        // Replacing a key while connected changes nothing in the configuration.
        if stores, had { startPolling(provider) }
      } catch {
        guard !Task.isCancelled, let self, !isShutDown else { return }
        notice =
          (error as? KeychainError)?.description ?? L10n.string("The Keychain request failed.")
        // The Keychain still holds whatever it held before, so keep watching with it.
        startPolling(provider)
      }
    }
  }

  private func currentProvider(
    _ provider: QuotaProviderID, _ generation: UInt64
  ) async throws -> any QuotaProvider {
    if let cached = providers[provider] { return cached }
    let credential = try await credential(for: provider)
    try Task.checkCancellation()
    // The key or a setting may have changed while the Keychain was being read.
    guard isCurrent(provider, generation) else { throw CancellationError() }
    guard let built = makeProvider(provider, configuration, credential) else {
      throw QuotaError.notConfigured(L10n.string("this provider"))
    }
    providers[provider] = built
    return built
  }

  /// `nil` for providers that need no key.
  private func credential(for provider: QuotaProviderID) async throws -> String? {
    guard let item = Self.keychainItem(for: provider) else { return nil }
    var secret: String?
    do {
      _ = try await context.requestAccess(to: .keychain) { [keychain] in
        secret = try await keychain.secret(for: item)
        return secret != nil
      }
    } catch is KeychainError {
      throw QuotaError.keychain
    }
    guard let secret, !secret.isEmpty else { throw QuotaError.missingCredential }
    return secret
  }

  // MARK: Persistence

  private func configurationChanged(from old: AIQuotaConfiguration) {
    guard configuration != old, !isShutDown else { return }
    saveConfiguration()
    usage.apply(configuration.usage)
    let restartAll = configuration.refreshInterval != old.refreshInterval
    for provider in QuotaProviderID.allCases {
      let (before, now) = (old.readiness(of: provider), configuration.readiness(of: provider))
      if now == .ready, before != .ready {
        providers[provider] = nil
        // Finishing a text field (the last letter of a username) must not send a request per key.
        let isDeliberate = isDeliberateSwitch(provider, from: old)
        startPolling(provider, after: isDeliberate ? 0 : Self.editDebounce)
      } else if now != .ready, before == .ready {
        stopPolling(provider)
        providers[provider] = nil
        states[provider] = nil
        failures[provider] = nil
        clearData(of: provider)
      } else if now == .ready,
        settings(of: provider, in: old) != settings(of: provider, in: configuration)
      {
        providers[provider] = nil
        startPolling(provider, after: Self.editDebounce)
      } else if now != .ready, before != .ready, now == .disabled {
        // Turned off while it was still waiting for a setting.
        states[provider] = nil
      }
    }
    if restartAll {
      for provider in configuration.readyProviders where pollTasks[provider] != nil {
        startPolling(provider, after: Self.editDebounce)
      }
    }
    if configuration.warningThreshold != old.warningThreshold {
      // A new threshold is judged against what is already known, without any request.
      reevaluateAlerts()
    }
  }

  /// A toggle or a saved key says "start now"; filling in a text field does not.
  private func isDeliberateSwitch(_ provider: QuotaProviderID, from old: AIQuotaConfiguration)
    -> Bool
  {
    switch provider {
    case .claude:
      old.claude.isEnabled != configuration.claude.isEnabled
        || old.claude.hasCredential != configuration.claude.hasCredential
    case .copilot:
      old.copilot.isEnabled != configuration.copilot.isEnabled
        || old.copilot.hasCredential != configuration.copilot.hasCredential
    case .codex:
      old.codex.isEnabled != configuration.codex.isEnabled
    case .cursor:
      old.cursor.isEnabled != configuration.cursor.isEnabled
        || old.cursor.useEnterpriseSnapshotFallback
          != configuration.cursor.useEnterpriseSnapshotFallback
    case .gemini: false
    }
  }

  private func settings(of provider: QuotaProviderID, in configuration: AIQuotaConfiguration)
    -> AnyHashable
  {
    switch provider {
    case .claude: AnyHashable(configuration.claude)
    case .copilot: AnyHashable(configuration.copilot)
    case .codex: AnyHashable(configuration.codex)
    case .cursor: AnyHashable(configuration.cursor)
    case .gemini: AnyHashable(0)
    }
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("AIQuotaConfiguration must always be encodable: \(error)")
    }
  }

  private func persistAlerts() {
    do {
      try context.setPreference(alerts, forKey: Self.alertsKey)
    } catch PluginContextError.inactive {
    } catch {
      assertionFailure("AlertTracker must always be encodable: \(error)")
    }
  }
}
