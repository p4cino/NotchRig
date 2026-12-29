import Foundation
import NotchCore
import NotchPluginSDK
import Synchronization

@testable import PluginCleaningLock

@MainActor
final class CleaningLockFakeHost: PluginHost {
  var activities: [String: LiveActivity] = [:]
  var commands: [PluginCommand] = []
  var publishedCount = 0

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    publishedCount += 1
    activities[activity.key] = activity
  }

  func endActivity(key: String, from plugin: PluginID) {
    activities.removeValue(forKey: key)
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands = commands
  }
}

@MainActor
final class CleaningLockFakeClock {
  private struct Sleeper {
    let deadline: TimeInterval
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var wall = Date(timeIntervalSince1970: 1_798_000_000)
  private let monotonicState = Mutex<TimeInterval>(1000)
  private var sleepers: [UUID: Sleeper] = [:]

  var sleeperCount: Int { sleepers.count }
  var monotonic: TimeInterval { monotonicState.withLock { $0 } }

  var clock: CleaningLockClock {
    CleaningLockClock(
      now: { self.wall },
      uptime: { self.monotonicState.withLock { $0 } },
      sleep: { try await self.sleep($0) }
    )
  }

  func advance(by seconds: TimeInterval) async {
    await CleaningLockTestSupport.settle()
    wall = wall.addingTimeInterval(seconds)
    let now = monotonicState.withLock { value -> TimeInterval in
      value += seconds
      return value
    }
    let due = sleepers.filter { $0.value.deadline <= now }
    for (id, sleeper) in due {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await CleaningLockTestSupport.settle()
  }

  /// Jumps wall clock backwards without affecting monotonic time (simulating NTP adjustment).
  func rollbackWallClock(by seconds: TimeInterval) {
    wall = wall.addingTimeInterval(-seconds)
  }

  private func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = monotonic + interval
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { continuation in
        sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
      }
    }
  }
}

enum CleaningLockTestSupport {
  @MainActor
  static func settle() async {
    for _ in 0..<20 { await Task.yield() }
    for _ in 0..<3 {
      try? await Task.sleep(for: .milliseconds(1))
      for _ in 0..<20 { await Task.yield() }
    }
  }
}

final class CleaningLockFakePermissions: CleaningLockPermissionClient, Sendable {
  private struct State: Sendable {
    var trusted: Bool
    var promptResult: Bool
    var trustedChecks = 0
    var promptCount = 0
  }

  private let state: Mutex<State>

  init(trusted: Bool = true, promptResult: Bool = true) {
    self.state = Mutex(State(trusted: trusted, promptResult: promptResult))
  }

  var trustedChecks: Int { state.withLock { $0.trustedChecks } }
  var promptCount: Int { state.withLock { $0.promptCount } }

  func isTrusted() -> Bool {
    state.withLock {
      $0.trustedChecks += 1
      return $0.trusted
    }
  }

  func requestAccess() -> Bool {
    state.withLock {
      $0.promptCount += 1
      return $0.promptResult
    }
  }
}

@MainActor
final class CleaningLockFakeGuard: CleaningLockGuard {
  var secureInputEnabled = false
  var activationResult = true
  private(set) var activateCount = 0
  private(set) var deactivateCount = 0
  private(set) var isActive = false
  private(set) var lastEscapeCount = 0
  private var onEvent: (@MainActor @Sendable (CleaningLockGuardEvent) -> Void)?

  func isSecureEventInputEnabled() -> Bool { secureInputEnabled }

  func activate(
    autoUnlockAt: Date,
    clock: CleaningLockClock,
    onEvent: @escaping @MainActor @Sendable (CleaningLockGuardEvent) -> Void
  ) -> Bool {
    activateCount += 1
    guard activationResult else { return false }
    isActive = true
    self.onEvent = onEvent
    return true
  }

  func updateOverlay(escapeCount: Int, requiredEscapes: Int, autoUnlockAt: Date) {
    lastEscapeCount = escapeCount
  }

  func deactivate() {
    deactivateCount += 1
    isActive = false
    onEvent = nil
  }

  func send(_ event: CleaningLockGuardEvent) {
    onEvent?(event)
  }
}
