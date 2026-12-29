import Foundation
import NotchPluginSDK
import Observation

/// Lifecycle interface implemented by ``LocalAPISocketServer`` and test doubles.
@MainActor
protocol LocalAPIServerControlling: AnyObject {
  func start(handler: @escaping @MainActor @Sendable (LocalAPIRequest) -> LocalAPIResponse) throws
  func stop()
}

/// Coordinates active script Live Activities, single-task TTL expiry, commands, and socket server.
@Observable
@MainActor
final class LocalAPICoordinator {
  enum ServerStatus: Equatable, Sendable {
    case stopped
    case listening(path: String)
    case failed(message: String)
  }

  static let clearCommandKey = "local-api.clear"

  private(set) var activities: [LocalActivitySnapshot] = []
  private(set) var serverStatus: ServerStatus = .stopped
  private(set) var isStopped = false
  let socketPath: String

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let clock: LocalAPIClock
  @ObservationIgnored private let serverFactory: (String) -> any LocalAPIServerControlling
  @ObservationIgnored private var server: (any LocalAPIServerControlling)?
  @ObservationIgnored private var expiryTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var expiryGeneration: UInt64 = 0

  init(
    context: PluginContext,
    socketPath: String,
    clock: LocalAPIClock = .system,
    serverFactory: @escaping (String) -> any LocalAPIServerControlling
  ) {
    self.context = context
    self.socketPath = socketPath
    self.clock = clock
    self.serverFactory = serverFactory
  }

  var exampleCommand: String {
    let base =
      "notchctl publish --key build --title \"Build\" --icon hammer.fill --progress 0.5 --ttl 120"
    let defaultPath = LocalAPISocketPath.defaultPathWithoutEnv()
    if socketPath == defaultPath {
      return base
    }
    return "notchctl --socket \(shellQuoted(socketPath)) " + base.dropFirst("notchctl ".count)
  }

  /// Registers the Command Palette action and starts the local Unix socket server.
  func start() {
    guard !isStopped else { return }
    registerCommands()

    let instance = serverFactory(socketPath)
    server = instance
    let expectedGeneration = generation
    do {
      try instance.start { [weak self] request in
        guard let self, !self.isStopped, self.generation == expectedGeneration else {
          return .error("Local API plugin is stopped.")
        }
        return self.handle(request)
      }
      serverStatus = .listening(path: socketPath)
    } catch {
      instance.stop()
      server = nil
      serverStatus = .failed(message: error.localizedDescription)
    }
  }

  /// Handles a decoded request from the socket server or directly from tests.
  func handle(_ request: LocalAPIRequest) -> LocalAPIResponse {
    guard !isStopped, context.isActive else {
      return .error("Local API plugin is stopped.")
    }

    let validated: LocalAPIRequest
    do {
      validated = try request.validated()
    } catch {
      return .error(error.localizedDescription)
    }

    pruneExpired()

    switch validated {
    case .ping:
      rescheduleExpiryTask()
      return .ok(version: LocalAPIProtocol.protocolVersion)

    case .list:
      rescheduleExpiryTask()
      return .ok(activities: activities)

    case .clear:
      clearAll()
      return .ok(activities: [])

    case .end(let key):
      let removed = endActivity(key: key)
      if !removed {
        return .error("No active activity with key '\(key)'.")
      }
      return .ok()

    case .publish(let payload):
      return publish(payload)
    }
  }

  /// Ends a single script activity by key. Returns `true` if one was removed.
  @discardableResult
  func endActivity(key: String) -> Bool {
    guard !isStopped else { return false }
    guard let index = activities.firstIndex(where: { $0.key == key }) else {
      return false
    }
    activities.remove(at: index)
    context.endActivity(key: key)
    rescheduleExpiryTask()
    return true
  }

  /// Ends every active script activity and cancels any pending TTL expiry task.
  func clearAll() {
    guard !isStopped else { return }
    let keys = activities.map(\.key)
    activities.removeAll()
    for key in keys {
      context.endActivity(key: key)
    }
    cancelExpiryTask()
  }

  /// Synchronously stops the server, cancels TTL expiry, withdraws all activities and commands.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation &+= 1
    cancelExpiryTask()

    server?.stop()
    server = nil
    serverStatus = .stopped

    let keys = activities.map(\.key)
    activities.removeAll()
    for key in keys {
      context.endActivity(key: key)
    }
    context.setCommands([])
  }

  // MARK: - Publishing & TTL Scheduling

  private func publish(_ payload: LocalPublishRequest) -> LocalAPIResponse {
    let existingIndex = activities.firstIndex(where: { $0.key == payload.key })
    if existingIndex == nil, activities.count >= LocalAPIProtocol.maxActiveActivities {
      return .error(
        "Maximum of \(LocalAPIProtocol.maxActiveActivities) concurrent script activities reached."
      )
    }

    let now = clock.now()
    let startsAt: Date?
    let endsAt: Date?
    switch payload.kind {
    case .text, .progress:
      startsAt = nil
      endsAt = nil
    case .countdown:
      startsAt = now
      endsAt = now.addingTimeInterval(payload.seconds ?? 0)
    case .elapsed:
      startsAt = now.addingTimeInterval(-(payload.seconds ?? 0))
      endsAt = nil
    }

    let priority = LocalActivityPriority.clamped(
      (payload.priority ?? .standard).liveActivityPriority
    )
    let expiresAt = payload.ttlSeconds.map { now.addingTimeInterval(Double($0)) }
    let snapshot = LocalActivitySnapshot(
      key: payload.key,
      title: payload.title,
      systemImage: payload.systemImage ?? LocalAPIProtocol.defaultSystemImage,
      kind: payload.kind,
      text: payload.text,
      value: payload.value,
      startsAt: startsAt,
      endsAt: endsAt,
      priority: priority,
      expiresAt: expiresAt
    )

    if let existingIndex {
      activities[existingIndex] = snapshot
    } else {
      activities.append(snapshot)
    }

    context.publish(snapshot.makeLiveActivity(now: now))
    rescheduleExpiryTask()
    return .ok()
  }

  private func pruneExpired() {
    let now = clock.now()
    var remaining: [LocalActivitySnapshot] = []
    remaining.reserveCapacity(activities.count)

    for snapshot in activities {
      if let expiresAt = snapshot.expiresAt, expiresAt <= now {
        context.endActivity(key: snapshot.key)
      } else {
        remaining.append(snapshot)
      }
    }
    activities = remaining
  }

  private func cancelExpiryTask() {
    expiryGeneration &+= 1
    expiryTask?.cancel()
    expiryTask = nil
  }

  /// Maintains at most ONE sleeping task for the earliest upcoming TTL deadline.
  private func rescheduleExpiryTask() {
    cancelExpiryTask()
    guard !isStopped, context.isActive else { return }

    guard let nextDeadline = activities.compactMap(\.expiresAt).min() else {
      return
    }

    let delay = max(0, nextDeadline.timeIntervalSince(clock.now()))
    let expectedGeneration = generation
    let expectedExpiryGeneration = expiryGeneration

    expiryTask = context.run { [weak self, clock] in
      do {
        try await clock.sleep(delay)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      guard
        let self,
        !self.isStopped,
        self.generation == expectedGeneration,
        self.expiryGeneration == expectedExpiryGeneration
      else {
        return
      }
      self.pruneExpired()
      self.rescheduleExpiryTask()
    }
  }

  private func registerCommands() {
    context.setCommands([
      PluginCommand(
        key: Self.clearCommandKey,
        title: L10n.string("Clear Script Activities"),
        keywords: ["api", "cli", "notchctl", "script", "clear", "live activity"],
        systemImage: "xmark.circle"
      ) { [weak self] in
        self?.clearAll()
      }
    ])
  }

  private func shellQuoted(_ path: String) -> String {
    if path.allSatisfy({ $0.isLetter || $0.isNumber || "/._-".contains($0) }) {
      return path
    }
    return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}
