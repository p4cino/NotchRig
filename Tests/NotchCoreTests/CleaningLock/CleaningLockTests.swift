import Foundation
import NotchCore
import NotchPluginSDK
import Synchronization
import Testing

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
      wallNow: { self.wall },
      monotonicNow: { self.monotonicState.withLock { $0 } },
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

@Suite("PluginCleaningLock")
struct CleaningLockTests {
  @Test("Auto-unlock timeout is strictly clamped to 30...300 seconds and never indefinite")
  func timeoutClamping() throws {
    #expect(CleaningLockConfiguration().autoUnlockSeconds == 60)
    #expect(CleaningLockConfiguration(autoUnlockSeconds: 0).autoUnlockSeconds == 30)
    #expect(CleaningLockConfiguration(autoUnlockSeconds: -10).autoUnlockSeconds == 30)
    #expect(CleaningLockConfiguration(autoUnlockSeconds: 9999).autoUnlockSeconds == 300)

    var config = CleaningLockConfiguration(autoUnlockSeconds: 60)
    config.autoUnlockSeconds = 5
    #expect(config.autoUnlockSeconds == 30)
    config.autoUnlockSeconds = 600
    #expect(config.autoUnlockSeconds == 300)

    let data = Data(#"{"autoUnlockSeconds": 99999}"#.utf8)
    let decoded = try JSONDecoder().decode(CleaningLockConfiguration.self, from: data)
    #expect(decoded.autoUnlockSeconds == 300)
  }

  @Test("5x Esc within 5s rolling window unlocks immediately; auto-repeat is ignored")
  func escapeFailsafeRollingWindow() {
    var machine = CleaningLockStateMachine()
    let wall = Date(timeIntervalSince1970: 100)
    let start = machine.lock(requestedSeconds: 60, wallNow: wall, monotonicNow: 10)
    #expect(start == .locked(autoUnlockSeconds: 60))

    // Presses at t=10, 11, 12, 13
    #expect(
      machine.recordEscapeKeyDown(monotonicNow: 10, isAutoRepeat: false)
        == .escapeProgress(count: 1, required: 5))
    #expect(
      machine.recordEscapeKeyDown(monotonicNow: 11, isAutoRepeat: false)
        == .escapeProgress(count: 2, required: 5))
    // Auto-repeats must not advance the count.
    #expect(
      machine.recordEscapeKeyDown(monotonicNow: 11.1, isAutoRepeat: true)
        == .escapeProgress(count: 2, required: 5))
    #expect(
      machine.recordEscapeKeyDown(monotonicNow: 12, isAutoRepeat: false)
        == .escapeProgress(count: 3, required: 5))
    #expect(
      machine.recordEscapeKeyDown(monotonicNow: 13, isAutoRepeat: false)
        == .escapeProgress(count: 4, required: 5))

    // Wait past t=15.5 so t=10 expires from rolling 5s window -> count becomes 3 + 1 = 4.
    #expect(
      machine.recordEscapeKeyDown(monotonicNow: 15.5, isAutoRepeat: false)
        == .escapeProgress(count: 4, required: 5))
    // 5th valid press inside [10.5, 15.9] unlocks immediately.
    #expect(
      machine.recordEscapeKeyDown(monotonicNow: 15.9, isAutoRepeat: false)
        == .unlocked(reason: .escapeFailsafe))
    #expect(!machine.state.isLocked)
  }

  @Test("Start does zero work, never prompts, and stop() releases everything cleanly")
  @MainActor
  func lazyPermissionsAndStop() async {
    let host = CleaningLockFakeHost()
    let store = InMemoryStore()
    let context = PluginContext(manifest: CleaningLockPlugin.manifest, host: host, store: store)
    let inputGuard = CleaningLockFakeGuard()
    let permissions = CleaningLockFakePermissions(trusted: false, promptResult: false)
    let clock = CleaningLockFakeClock()
    let plugin = CleaningLockPlugin(
      inputGuard: inputGuard, permissions: permissions, clock: clock.clock)

    plugin.start(context: context)
    #expect(permissions.trustedChecks == 0)
    #expect(permissions.promptCount == 0)
    #expect(inputGuard.activateCount == 0)
    #expect(clock.sleeperCount == 0)
    #expect(host.activities.isEmpty)
    #expect(host.commands.map(\.key) == ["cleaning-lock.start"])

    // Denied permission keeps unlocked and does not activate guard.
    await plugin.model?.startLock()
    #expect(permissions.promptCount == 1)
    #expect(inputGuard.activateCount == 0)
    #expect(plugin.model?.isLocked == false)
    #expect(plugin.model?.notice != nil)

    plugin.stop()
    #expect(inputGuard.deactivateCount == 1)
    #expect(clock.sleeperCount == 0)
    #expect(host.commands.isEmpty)
    #expect(host.activities.isEmpty)
  }

  @Test("Tap creation failure and secure event input fail open before showing overlays")
  @MainActor
  func failOpenOnCreationAndSecureInput() async {
    let host = CleaningLockFakeHost()
    let context = PluginContext(
      manifest: CleaningLockPlugin.manifest, host: host, store: InMemoryStore())
    let inputGuard = CleaningLockFakeGuard()
    let permissions = CleaningLockFakePermissions(trusted: true)
    let clock = CleaningLockFakeClock()
    let model = CleaningLockModel(
      context: context, inputGuard: inputGuard, permissions: permissions, clock: clock.clock)

    inputGuard.secureInputEnabled = true
    await model.startLock()
    #expect(!model.isLocked)
    #expect(inputGuard.activateCount == 0)
    #expect(host.activities.isEmpty)

    inputGuard.secureInputEnabled = false
    inputGuard.activationResult = false
    await model.startLock()
    #expect(!model.isLocked)
    #expect(inputGuard.activateCount == 1)
    #expect(inputGuard.deactivateCount == 1)
    #expect(host.activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test("Monotonic auto-timeout unlocks even after wall-clock rollback; tap disable fails open")
  @MainActor
  func monotonicTimeoutAndTapDisable() async {
    let host = CleaningLockFakeHost()
    let context = PluginContext(
      manifest: CleaningLockPlugin.manifest, host: host, store: InMemoryStore())
    let inputGuard = CleaningLockFakeGuard()
    let permissions = CleaningLockFakePermissions(trusted: true)
    let clock = CleaningLockFakeClock()
    let model = CleaningLockModel(
      context: context, inputGuard: inputGuard, permissions: permissions, clock: clock.clock)
    model.configuration.autoUnlockSeconds = 30

    await model.startLock()
    await CleaningLockTestSupport.settle()
    #expect(model.isLocked)
    #expect(host.activities[CleaningLockModel.activityKey]?.priority == .critical)
    #expect(clock.sleeperCount == 1)

    // Wall clock jumps backwards by 2 hours; monotonic safety timer must still fire at 30s.
    clock.rollbackWallClock(by: 7200)
    await clock.advance(by: 29)
    #expect(model.isLocked)
    await clock.advance(by: 1)
    #expect(!model.isLocked)
    #expect(!inputGuard.isActive)
    #expect(host.activities.isEmpty)
    #expect(clock.sleeperCount == 0)

    // Re-lock and simulate OS disabling the tap.
    await model.startLock()
    #expect(model.isLocked)
    inputGuard.send(.tapDisabledByTimeout)
    #expect(!model.isLocked)
    #expect(!inputGuard.isActive)
    #expect(host.activities.isEmpty)

    // Re-lock and simulate system sleep.
    await model.startLock()
    #expect(model.isLocked)
    inputGuard.send(.systemSleep)
    #expect(!model.isLocked)
    #expect(!inputGuard.isActive)

    // Re-lock and simulate 5th Esc guard fast-path.
    await model.startLock()
    #expect(model.isLocked)
    inputGuard.send(
      .escapeKeyDown(isAutoRepeat: false, monotonicNow: clock.monotonic, triggeredFailsafe: true))
    #expect(!model.isLocked)
    #expect(!inputGuard.isActive)

    // Late callback after unlock/stop does nothing.
    let deactivatesBefore = inputGuard.deactivateCount
    inputGuard.send(.tapDisabledByUserInput)
    #expect(inputGuard.deactivateCount == deactivatesBefore)
    model.stop()
  }
}
