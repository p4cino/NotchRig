import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginCleaningLock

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
