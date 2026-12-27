import Foundation
import NotchPluginSDK
import Observation

/// Handle to a running out-of-process external plugin.
public protocol ExternalPluginProcess: AnyObject, Sendable {
  /// Sends a host message over stdin. Returns `false` if the pipe is closed or encoding failed.
  @discardableResult
  func send(_ message: ExternalPluginHostMessage) -> Bool
  /// Synchronously and idempotently terminates the plugin process group.
  func terminate()
}

/// Events emitted by an `ExternalPluginProcess` back to `ExternalPluginSupervisor`.
public enum ExternalPluginProcessEvent: Sendable {
  case line(Data)
  case protocolError(String)
  case exited(exitCode: Int32)
  case launchFailed(String)
}

/// Launches external plugin processes outside the Notch Hub host process.
@MainActor
public protocol ExternalPluginProcessHost: AnyObject {
  func launch(
    plugin: DiscoveredExternalPlugin,
    pluginsDirectory: URL?,
    onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
  ) -> (any ExternalPluginProcess)?
}

/// Default inert process host used when external plugin execution is unavailable or disabled in
/// unit tests.
@MainActor
public final class UnavailableExternalPluginProcessHost: ExternalPluginProcessHost {
  public init() {}

  public func launch(
    plugin: DiscoveredExternalPlugin,
    pluginsDirectory: URL?,
    onEvent: @escaping @MainActor @Sendable (ExternalPluginProcessEvent) -> Void
  ) -> (any ExternalPluginProcess)? {
    nil
  }
}

/// Manages discovery, SHA-256 trust verification, lifecycle, crash isolation, and host bridging
/// for out-of-process external `.notchplugin` bundles.
@Observable
@MainActor
public final class ExternalPluginSupervisor {
  public static let maxActivitiesPerPlugin = 16

  public struct ExpandedCard: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
      self.title = title
      self.body = body
    }
  }

  public enum RuntimeState: Equatable, Sendable {
    case stopped
    case starting
    case running
    case failed(reason: String)
    case crashed(exitCode: Int32, reason: String)
  }

  public struct ManagedPlugin: Identifiable, Equatable, Sendable {
    public let discovered: DiscoveredExternalPlugin
    public let trustStatus: ExternalPluginTrustStore.TrustStatus
    public let runtimeState: RuntimeState
    public let expandedCard: ExpandedCard?

    public var id: PluginID { discovered.id }
    public var manifest: PluginManifest { discovered.sdkManifest }
  }

  public let pluginsDirectory: URL?
  public let trustStore: ExternalPluginTrustStore

  /// Valid plugins found on the most recent scan, sorted by identifier.
  public private(set) var discovered: [DiscoveredExternalPlugin] = []
  /// Per-bundle validation/discovery failures from the most recent scan.
  public private(set) var discoveryErrors: [ExternalPluginDiscoveryError] = []
  /// Current runtime state per plugin identifier.
  public private(set) var runtimeStates: [PluginID: RuntimeState] = [:]
  /// Latest expanded card content reported by running external plugins.
  public private(set) var expandedCards: [PluginID: ExpandedCard] = [:]
  /// Latest trust-approval error (for example, when a binary changed while a confirmation dialog
  /// was open).
  public private(set) var lastTrustError: String?

  @ObservationIgnored private let fileSystem: any ExternalPluginFileSystem
  @ObservationIgnored private let processHost: any ExternalPluginProcessHost
  @ObservationIgnored private let activities: LiveActivityCoordinator
  @ObservationIgnored private let commands: CommandPaletteRegistry
  @ObservationIgnored private let currentSDKVersion: NotchPluginSDKVersion
  @ObservationIgnored private let handshakeTimeout: Duration
  @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
  @ObservationIgnored private let reservedIDsProvider: @MainActor () -> Set<PluginID>
  @ObservationIgnored private let onLog:
    (@MainActor (PluginID, ExternalPluginMessage.LogLevel, String) -> Void)?

  @ObservationIgnored private var sessions: [PluginID: Session] = [:]
  @ObservationIgnored private var publishedActivityKeys: [PluginID: Set<String>] = [:]

  private final class Session {
    let token: UUID
    let plugin: DiscoveredExternalPlugin
    let process: any ExternalPluginProcess
    var didCompleteHandshake = false
    var handshakeTask: Task<Void, Never>?

    init(
      token: UUID,
      plugin: DiscoveredExternalPlugin,
      process: any ExternalPluginProcess
    ) {
      self.token = token
      self.plugin = plugin
      self.process = process
    }
  }

  public init(
    pluginsDirectory: URL? = nil,
    fileSystem: any ExternalPluginFileSystem = SystemExternalPluginFileSystem(),
    trustStore: ExternalPluginTrustStore,
    processHost: any ExternalPluginProcessHost,
    activities: LiveActivityCoordinator,
    commands: CommandPaletteRegistry,
    currentSDKVersion: NotchPluginSDKVersion = .current,
    handshakeTimeout: Duration = .seconds(5),
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    reservedIDsProvider: @escaping @MainActor () -> Set<PluginID> = { [] },
    onLog: (@MainActor (PluginID, ExternalPluginMessage.LogLevel, String) -> Void)? = nil
  ) {
    self.pluginsDirectory = pluginsDirectory
    self.fileSystem = fileSystem
    self.trustStore = trustStore
    self.processHost = processHost
    self.activities = activities
    self.commands = commands
    self.currentSDKVersion = currentSDKVersion
    self.handshakeTimeout = handshakeTimeout
    self.sleep = sleep
    self.reservedIDsProvider = reservedIDsProvider
    self.onLog = onLog
  }

  /// Whether at least one external plugin is currently running.
  public var hasRunningPlugin: Bool {
    runtimeStates.values.contains(.running)
  }

  /// Combined view of every discovered plugin with its trust status, runtime state, and card.
  public var managedPlugins: [ManagedPlugin] {
    discovered.map { plugin in
      ManagedPlugin(
        discovered: plugin,
        trustStatus: trustStore.status(for: plugin.id, executableSHA256: plugin.executableSHA256),
        runtimeState: runtimeStates[plugin.id] ?? .stopped,
        expandedCard: expandedCards[plugin.id]
      )
    }
  }

  /// Running external plugins whose manifest passes the supplied Focus policy.
  public func visibleRunningPlugins(under policy: FocusFilterPolicy) -> [ManagedPlugin] {
    managedPlugins.filter { entry in
      entry.runtimeState == .running && policy.allows(entry.manifest)
    }
  }

  /// Returns the current expanded notch card for `pluginID`, if the plugin is running and set one.
  public func expandedCard(for pluginID: PluginID) -> ExpandedCard? {
    guard runtimeStates[pluginID] == .running else { return nil }
    return expandedCards[pluginID]
  }

  /// Rescans `pluginsDirectory`, invalidates trust for any modified binary, and stops any running
  /// plugin that disappeared or whose binary hash changed.
  public func rescan() {
    lastTrustError = nil
    guard let pluginsDirectory else {
      stopAll()
      discovered = []
      discoveryErrors = []
      runtimeStates = [:]
      return
    }

    let reservedIDs = reservedIDsProvider()
    let result = ExternalPluginDiscovery.scan(
      directory: pluginsDirectory,
      fileSystem: fileSystem,
      currentSDKVersion: currentSDKVersion,
      reservedIDs: reservedIDs
    )
    let byID = Dictionary(uniqueKeysWithValues: result.plugins.map { ($0.id, $0) })

    // Stop any running plugin that vanished, collided with a reserved ID, or whose digest changed.
    for (id, session) in Array(sessions) {
      guard
        !reservedIDs.contains(id),
        let latest = byID[id],
        latest.executableSHA256 == session.plugin.executableSHA256
      else {
        stop(plugin: id)
        continue
      }
    }

    let invalidated = trustStore.verifyAndInvalidateStaleTrust(against: result.plugins)
    for id in invalidated {
      stop(plugin: id)
    }

    discovered = result.plugins
    discoveryErrors = result.errors

    // Prune stale runtime state for removed bundles while initializing new bundles to `.stopped`.
    let currentIDs = Set(byID.keys)
    runtimeStates = runtimeStates.filter { currentIDs.contains($0.key) }
    for plugin in result.plugins where runtimeStates[plugin.id] == nil {
      runtimeStates[plugin.id] = .stopped
    }
  }

  /// Clears any previously recorded trust-approval error message.
  public func clearTrustError() {
    lastTrustError = nil
  }

  /// Scans `pluginsDirectory` and launches only plugins that are both explicitly trusted (matching
  /// SHA-256) and enabled. Never spawns untrusted, invalidated, reserved, or disabled plugins.
  public func startTrustedPlugins() {
    rescan()
    let reservedIDs = reservedIDsProvider()
    for plugin in discovered {
      guard !reservedIDs.contains(plugin.id) else { continue }
      guard
        trustStore.isTrustedAndEnabled(
          for: plugin.id, executableSHA256: plugin.executableSHA256)
      else {
        continue
      }
      launch(plugin)
    }
  }

  /// Records explicit user trust for `expectedSHA256`, enables `id`, and starts it.
  ///
  /// Refuses and returns `false` if the plugin vanished, collides with a built-in plugin ID, or
  /// its discovered executable SHA-256 no longer matches `expectedSHA256`.
  @discardableResult
  public func trustAndEnable(_ id: PluginID, expectedSHA256: String) -> Bool {
    guard !reservedIDsProvider().contains(id) else {
      lastTrustError = "Cannot trust '\(id)': identifier is reserved by a built-in plugin."
      return false
    }
    guard let plugin = discovered.first(where: { $0.id == id }) else {
      lastTrustError = "Plugin '\(id)' is no longer available. Click Rescan to refresh."
      return false
    }
    guard plugin.executableSHA256.lowercased() == expectedSHA256.lowercased() else {
      lastTrustError =
        "The executable for '\(plugin.manifest.name)' changed while awaiting approval. "
        + "Rescan and review the new binary before trusting it."
      return false
    }
    lastTrustError = nil
    trustStore.trustAndEnable(pluginID: id, executableSHA256: plugin.executableSHA256)
    launch(plugin)
    return true
  }

  /// Enables or disables a discovered plugin. Refuses to enable unless already trusted for the
  /// current binary SHA-256 and not reserved by a built-in plugin.
  @discardableResult
  public func setEnabled(_ isEnabled: Bool, for id: PluginID) -> Bool {
    guard let plugin = discovered.first(where: { $0.id == id }) else { return false }
    if isEnabled {
      guard !reservedIDsProvider().contains(id) else { return false }
      guard trustStore.setEnabled(true, for: id, currentSHA256: plugin.executableSHA256) else {
        return false
      }
      launch(plugin)
      return true
    } else {
      _ = trustStore.setEnabled(false, for: id, currentSHA256: plugin.executableSHA256)
      stop(plugin: id)
      return true
    }
  }

  /// Revokes trust for `id`, stops its process immediately, and removes all contributions.
  public func revokeTrust(for id: PluginID) {
    stop(plugin: id)
    trustStore.revoke(for: id)
  }

  /// Synchronously stops `id`, cancels its handshake timer, and withdraws all activities, commands,
  /// and expanded card content.
  public func stop(plugin id: PluginID) {
    if let session = sessions.removeValue(forKey: id) {
      session.handshakeTask?.cancel()
      session.handshakeTask = nil
      _ = session.process.send(.stop)
      session.process.terminate()
    }
    clearContributions(for: id)
    runtimeStates[id] = .stopped
  }

  /// Synchronously stops every running external plugin without altering persisted trust choices.
  public func stopAll() {
    let runningIDs = Array(sessions.keys)
    for id in runningIDs {
      stop(plugin: id)
    }
  }

  /// Alias for `stopAll()`, matching `PluginRegistry.shutDown()`.
  public func shutDown() {
    stopAll()
  }

  // MARK: - Launch & Event Handling

  private func launch(_ plugin: DiscoveredExternalPlugin) {
    let id = plugin.id
    guard !reservedIDsProvider().contains(id) else {
      runtimeStates[id] = .failed(reason: "Identifier '\(id)' is reserved by a built-in plugin.")
      return
    }
    guard
      trustStore.isTrustedAndEnabled(for: id, executableSHA256: plugin.executableSHA256)
    else {
      return
    }
    stop(plugin: id)

    let token = UUID()
    runtimeStates[id] = .starting

    guard
      let process = processHost.launch(
        plugin: plugin,
        pluginsDirectory: pluginsDirectory,
        onEvent: { [weak self] event in
          self?.handleEvent(event, for: id, token: token)
        }
      )
    else {
      clearContributions(for: id)
      runtimeStates[id] = .failed(reason: "Could not launch plugin process.")
      return
    }

    let session = Session(token: token, plugin: plugin, process: process)
    sessions[id] = session

    let timeout = handshakeTimeout
    let sleep = self.sleep
    session.handshakeTask = Task { [weak self] in
      do {
        try await sleep(timeout)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.handleHandshakeTimeout(for: id, token: token)
    }
  }

  private func handleHandshakeTimeout(for id: PluginID, token: UUID) {
    guard let session = sessions[id], session.token == token, !session.didCompleteHandshake else {
      return
    }
    failSession(
      for: id,
      token: token,
      state: .failed(reason: "Handshake timed out before receiving 'ready'.")
    )
  }

  private func handleEvent(
    _ event: ExternalPluginProcessEvent,
    for id: PluginID,
    token: UUID
  ) {
    guard let session = sessions[id], session.token == token else {
      return
    }

    switch event {
    case .launchFailed(let reason):
      failSession(for: id, token: token, state: .failed(reason: reason))

    case .protocolError(let reason):
      failSession(for: id, token: token, state: .failed(reason: "Protocol error: \(reason)"))

    case .exited(let exitCode):
      failSession(
        for: id,
        token: token,
        state: .crashed(exitCode: exitCode, reason: "Plugin exited with status \(exitCode).")
      )

    case .line(let line):
      handleIncomingLine(line, for: session)
    }
  }

  private func handleIncomingLine(_ line: Data, for session: Session) {
    let id = session.plugin.id
    let token = session.token

    let message: ExternalPluginMessage
    do {
      message = try ExternalPluginWireCodec.decodePluginMessage(fromLine: line)
    } catch {
      failSession(
        for: id,
        token: token,
        state: .failed(reason: "Malformed protocol message: \(error.description)")
      )
      return
    }

    if !session.didCompleteHandshake {
      guard case .ready(let versionString) = message else {
        failSession(
          for: id,
          token: token,
          state: .failed(reason: "First message from plugin must be 'ready'.")
        )
        return
      }
      guard let required = NotchPluginSDKVersion.parse(versionString) else {
        failSession(
          for: id,
          token: token,
          state: .failed(reason: "Invalid SDK version '\(versionString)' in 'ready'.")
        )
        return
      }
      guard currentSDKVersion.isCompatible(with: required) else {
        failSession(
          for: id,
          token: token,
          state: .failed(
            reason:
              "Plugin SDK \(required) is incompatible with host SDK \(currentSDKVersion).")
        )
        return
      }
      session.didCompleteHandshake = true
      session.handshakeTask?.cancel()
      session.handshakeTask = nil
      runtimeStates[id] = .running
      if !session.process.send(.start) {
        failSession(
          for: id,
          token: token,
          state: .failed(reason: "Failed to send 'start' message to plugin.")
        )
      }
      return
    }

    switch message {
    case .ready:
      failSession(
        for: id,
        token: token,
        state: .failed(reason: "Unexpected duplicate 'ready' message.")
      )

    case .publishActivity(let payload):
      guard !reservedIDsProvider().contains(id) else {
        failSession(
          for: id,
          token: token,
          state: .failed(reason: "Identifier '\(id)' is reserved by a built-in plugin.")
        )
        return
      }
      var keys = publishedActivityKeys[id] ?? []
      if !keys.contains(payload.id), keys.count >= Self.maxActivitiesPerPlugin {
        onLog?(
          id, .warning,
          "Ignored activity '\(payload.id)': limit of \(Self.maxActivitiesPerPlugin) reached.")
        return
      }
      keys.insert(payload.id)
      publishedActivityKeys[id] = keys
      // Cap external plugin priority below `.critical` so external plugins cannot bypass Focus
      // filters.
      let effectivePriority = min(payload.priority, .timeSensitive)
      let activity = LiveActivity(
        key: payload.id,
        title: payload.title,
        systemImage: payload.systemImage,
        content: .text(payload.contentText),
        priority: effectivePriority
      )
      activities.publish(activity, from: id, category: session.plugin.manifest.category)

    case .clearActivity(let key):
      guard !reservedIDsProvider().contains(id) else { return }
      publishedActivityKeys[id]?.remove(key)
      activities.end(key: key, from: id)

    case .registerCommands(let payloads):
      guard !reservedIDsProvider().contains(id) else { return }
      let pluginCommands = payloads.map { payload in
        let commandKey = payload.key
        return PluginCommand(
          key: commandKey,
          title: payload.title,
          keywords: payload.keywords,
          systemImage: payload.systemImage
        ) { [weak self] in
          guard
            let self,
            let current = self.sessions[id],
            current.token == token,
            current.didCompleteHandshake
          else {
            return
          }
          _ = current.process.send(.performCommand(key: commandKey))
        }
      }
      commands.setCommands(pluginCommands, from: id)

    case .clearCommands:
      guard !reservedIDsProvider().contains(id) else { return }
      commands.removeAll(from: id)

    case .setExpandedText(let title, let body):
      expandedCards[id] = ExpandedCard(title: title, body: body)

    case .log(let level, let text):
      onLog?(id, level, text)
    }
  }

  private func failSession(for id: PluginID, token: UUID, state: RuntimeState) {
    guard let session = sessions[id], session.token == token else { return }
    sessions.removeValue(forKey: id)
    session.handshakeTask?.cancel()
    session.handshakeTask = nil
    session.process.terminate()
    clearContributions(for: id)
    runtimeStates[id] = state
  }

  private func clearContributions(for id: PluginID) {
    publishedActivityKeys[id] = nil
    expandedCards[id] = nil
    guard !reservedIDsProvider().contains(id) else { return }
    commands.removeAll(from: id)
    activities.endAll(from: id)
  }
}
