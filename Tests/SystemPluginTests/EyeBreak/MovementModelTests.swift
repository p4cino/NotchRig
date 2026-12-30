import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginEyeBreak

@Suite("Movement reminders: model and plugin")
@MainActor
struct MovementModelTests {
  @MainActor
  private struct Fixture {
    let host = EyeBreakFakeHost()
    let store = InMemoryStore()
    let observer = EyeBreakFakeObserver()
    let clock: EyeBreakFakeClock
    let plugin: EyeBreakPlugin
    let context: PluginContext

    init(now: Date = MovementTestDates.monday10) {
      clock = EyeBreakFakeClock(now: now)
      plugin = EyeBreakPlugin(observer: observer, clock: clock.clock)
      context = PluginContext(manifest: EyeBreakPlugin.manifest, host: host, store: store)
    }

    func started() throws -> MovementModel {
      plugin.start(context: context)
      return try #require(plugin.movementModel)
    }
  }

  private let activityKey = MovementModel.activityKey

  @Test("Starting the plugin does nothing: no task, no activity, only a Start command")
  func startDoesNothing() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.host.activities.isEmpty)
    #expect(model.state == .idle)
    let keys = fixture.host.commands.map(\.key)
    #expect(keys.contains("movement.start"))
    #expect(keys.contains("eye-break.start"))
    #expect(keys.filter { $0 == "movement.start" }.count == 1)
  }

  @Test("Full cycle: one sleeping task, reminder with Done, Done re-arms, stop leaves nothing")
  func fullCycle() async throws {
    let fixture = Fixture()
    let model = try fixture.started()

    model.startReminders()
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 1)
    #expect(fixture.host.activities.isEmpty)
    #expect(model.state == .waiting(nextAt: fixture.clock.now.addingTimeInterval(45 * 60)))

    await fixture.clock.advance(by: 45 * 60)
    #expect(model.state.isDue)
    let activity = try #require(fixture.host.activities[activityKey])
    #expect(activity.action?.title == "Done")
    #expect(activity.action?.commandKey == "movement.done")
    #expect(fixture.clock.sleeperCount == 1)
    let commandKeys = Set(fixture.host.commands.map(\.key))
    #expect(
      commandKeys.isSuperset(of: ["movement.done", "movement.snooze.5", "movement.snooze.10"]))

    // The activity's action key resolves to a live command that ends the reminder.
    let done = try #require(fixture.host.commands.first { $0.key == "movement.done" })
    done.perform()
    await EyeBreakTestSupport.settle()
    #expect(!model.state.isDue)
    #expect(fixture.host.activities[activityKey] == nil)
    #expect(fixture.clock.sleeperCount == 1)

    fixture.plugin.stop()
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.host.activities.isEmpty)
    #expect(fixture.host.commands.isEmpty)
    #expect(!fixture.observer.isAttached)
  }

  @Test("An unanswered reminder ends by itself after two minutes and the next one is armed")
  func reminderExpires() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    await fixture.clock.advance(by: 45 * 60)
    #expect(fixture.host.activities[activityKey] != nil)

    await fixture.clock.advance(by: 120)
    #expect(fixture.host.activities[activityKey] == nil)
    #expect(model.state == .waiting(nextAt: fixture.clock.now.addingTimeInterval(45 * 60)))
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test("Snooze for 5 and 10 minutes brings the reminder back at the right time")
  func snooze() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    await fixture.clock.advance(by: 45 * 60)

    model.snooze(minutes: 7)  // not an offered option
    #expect(model.state.isDue)

    model.snooze(minutes: 5)
    await EyeBreakTestSupport.settle()
    #expect(fixture.host.activities[activityKey] == nil)
    await fixture.clock.advance(by: 4 * 60)
    #expect(fixture.host.activities[activityKey] == nil)
    await fixture.clock.advance(by: 60)
    #expect(fixture.host.activities[activityKey] != nil)

    model.snooze(minutes: 10)
    await fixture.clock.advance(by: 10 * 60)
    #expect(model.state.isDue)
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test("A call, a lock and sleep pause both sections from the one observer")
  func sharedPauseConditions() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    let eye = try #require(fixture.plugin.model)
    model.startReminders()
    eye.startTimer()
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 2)

    fixture.observer.emit(.callStarted)
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 0)
    #expect(model.activePauseReasons == [.activeCall])
    #expect(eye.activePauseReasons == [.activeCall])

    fixture.observer.emit(.screenLocked)
    fixture.observer.emit(.callEnded)
    #expect(model.activePauseReasons == [.screenLocked])
    #expect(fixture.clock.sleeperCount == 0)

    fixture.observer.emit(.screenUnlocked)
    await EyeBreakTestSupport.settle()
    #expect(model.activePauseReasons.isEmpty)
    #expect(fixture.clock.sleeperCount == 2)

    fixture.observer.emit(.systemWillSleep)
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 0)
    fixture.observer.emit(.systemDidWake)
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 2)
  }

  @Test("A call that is already running when the plugin starts holds the reminders")
  func callAlreadyRunning() async throws {
    let fixture = Fixture()
    var environment = EyeBreakEnvironment()
    environment.apply(.callStarted)
    let model = MovementModel(
      context: fixture.context, clock: fixture.clock.clock, environment: environment)
    model.startReminders()
    await EyeBreakTestSupport.settle()
    #expect(model.state == .paused(remaining: 45 * 60, reasons: [.activeCall]))
    #expect(fixture.clock.sleeperCount == 0)

    model.handleEnvironmentEvent(.callEnded)
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 1)
    model.stop()
  }

  @Test("A reminder on screen disappears when a call starts and Live Activity ends")
  func callWithdrawsReminder() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    await fixture.clock.advance(by: 45 * 60)
    #expect(fixture.host.activities[activityKey] != nil)

    fixture.observer.emit(.callStarted)
    await EyeBreakTestSupport.settle()
    #expect(fixture.host.activities[activityKey] == nil)
    #expect(fixture.clock.sleeperCount == 0)

    fixture.observer.emit(.callEnded)
    await EyeBreakTestSupport.settle()
    await fixture.clock.advance(by: 60)
    #expect(model.state.isDue)
  }

  @Test("User pause and resume are separate from the environment")
  func userPause() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    model.pauseReminders()
    await EyeBreakTestSupport.settle()
    #expect(model.isUserPaused)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.host.commands.map(\.key).contains("movement.resume"))

    fixture.observer.emit(.callStarted)
    model.resumeReminders()
    await EyeBreakTestSupport.settle()
    #expect(model.activePauseReasons == [.activeCall])
    #expect(fixture.clock.sleeperCount == 0)

    fixture.observer.emit(.callEnded)
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 1)
  }

  @Test("Settings persist; the schedule does not")
  func persistence() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    model.configuration.intervalMinutes = 60
    model.configuration.kinds = [.water]
    model.configuration.workingHours.isEnabled = true
    model.configuration.workingHours.startMinute = 8 * 60
    fixture.plugin.stop()
    await EyeBreakTestSupport.settle()

    let second = EyeBreakPlugin(observer: EyeBreakFakeObserver(), clock: fixture.clock.clock)
    let context = PluginContext(
      manifest: EyeBreakPlugin.manifest, host: fixture.host, store: fixture.store)
    second.start(context: context)
    let restored = try #require(second.movementModel)
    #expect(restored.configuration.intervalMinutes == 60)
    #expect(restored.configuration.kinds == [.water])
    #expect(restored.configuration.workingHours.startMinute == 8 * 60)
    #expect(restored.state == .idle)
    #expect(fixture.clock.sleeperCount == 0)
    second.stop()
  }

  @Test("Changing the interval re-arms the countdown; the stored value stays in range")
  func intervalChange() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    await fixture.clock.advance(by: 10 * 60)
    model.configuration.intervalMinutes = 20
    await EyeBreakTestSupport.settle()
    #expect(model.state == .waiting(nextAt: fixture.clock.now.addingTimeInterval(20 * 60)))
    #expect(fixture.clock.sleeperCount == 1)
    model.configuration.intervalMinutes = 1
    #expect(model.configuration.intervalMinutes == 15)
  }

  @Test("Working hours: a Saturday start waits for Monday morning")
  func workingHoursSaturday() async throws {
    let saturday = MovementTestDates.date(2027, 1, 2, 12, 0)
    let fixture = Fixture(now: saturday)
    let model = try fixture.started()
    model.configuration.workingHours = MovementWorkingHours(
      isEnabled: true, startMinute: 9 * 60, endMinute: 17 * 60)
    model.startReminders()
    await EyeBreakTestSupport.settle()
    #expect(model.state == .waiting(nextAt: MovementTestDates.date(2027, 1, 4, 9, 45)))
    #expect(fixture.clock.sleeperCount == 1)

    await fixture.clock.advance(by: 45 * 3600)  // Monday 09:00: still closed until 09:45
    #expect(!model.state.isDue)
    await fixture.clock.advance(by: 45 * 60)
    #expect(model.state.isDue)
  }

  @Test("A clock or time zone change re-fits the armed date and re-arms the one task")
  func clockChange() async throws {
    let fixture = Fixture(now: MovementTestDates.date(2026, 12, 28, 16, 0))
    let model = try fixture.started()
    model.configuration.workingHours = MovementWorkingHours(
      isEnabled: true, startMinute: 9 * 60, endMinute: 17 * 60)
    model.startReminders()
    await EyeBreakTestSupport.settle()
    #expect(model.state == .waiting(nextAt: MovementTestDates.date(2026, 12, 28, 16, 45)))

    fixture.clock.calendar = MovementTestDates.calendar("Asia/Tokyo")
    fixture.observer.emit(.clockChanged)
    await EyeBreakTestSupport.settle()
    #expect(model.state == .waiting(nextAt: MovementTestDates.date(2026, 12, 29, 0, 45)))
    #expect(fixture.clock.sleeperCount == 1)
    #expect(model.activePauseReasons.isEmpty)
  }

  @Test("A wall clock that jumped past the deadline shows the reminder after the event")
  func clockJumpForward() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    await EyeBreakTestSupport.settle()
    fixture.clock.jump(to: fixture.clock.now.addingTimeInterval(2 * 3600))
    fixture.observer.emit(.clockChanged)
    await EyeBreakTestSupport.settle()
    #expect(model.state.isDue)
  }

  @Test("Stopping the plugin ignores late events and late actions")
  func stopIsFinal() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    await fixture.clock.advance(by: 45 * 60)
    fixture.plugin.stop()
    await EyeBreakTestSupport.settle()

    model.handleEnvironmentEvent(.callEnded)
    model.startReminders()
    model.markDone()
    model.snooze(minutes: 5)
    model.remindNow()
    await fixture.clock.advance(by: 3600)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(fixture.host.activities.isEmpty)
    #expect(fixture.host.commands.isEmpty)
    #expect(model.state == .idle)
  }

  @Test("Disabling the plugin through the context also silences it")
  func contextInvalidated() async throws {
    let fixture = Fixture()
    let model = try fixture.started()
    model.startReminders()
    await EyeBreakTestSupport.settle()
    fixture.context.invalidate()
    await EyeBreakTestSupport.settle()
    #expect(fixture.clock.sleeperCount == 0)
    model.remindNow()
    #expect(fixture.host.activities.isEmpty)
  }

  @Test("The manifest keeps its id and declares no permission")
  func manifest() {
    #expect(EyeBreakPlugin.manifest.id == PluginID("dev.notchrig.eye-break"))
    #expect(EyeBreakPlugin.manifest.permissions.isEmpty)
  }
}

#if os(macOS)
  import AppKit
  import SwiftUI

  @Suite("Breaks layout")
  @MainActor
  struct MovementLayoutTests {
    private let bounds = CGSize(width: 608, height: 192)

    private func assertFits<Content: View>(
      _ view: Content, sourceLocation: SourceLocation = #_sourceLocation
    ) {
      let size = NSHostingController(rootView: view).sizeThatFits(in: bounds)
      #expect(
        size.width <= bounds.width + 0.5, "width \(size.width)", sourceLocation: sourceLocation)
      #expect(
        size.height <= bounds.height + 0.5, "height \(size.height)", sourceLocation: sourceLocation)
      #expect(size.width > 0 && size.height > 0, sourceLocation: sourceLocation)
    }

    @Test("Both sections fit the expanded notch in every state")
    func fits() async throws {
      let host = EyeBreakFakeHost()
      let clock = EyeBreakFakeClock(now: MovementTestDates.monday10)
      let plugin = EyeBreakPlugin(observer: EyeBreakFakeObserver(), clock: clock.clock)
      plugin.start(
        context: PluginContext(
          manifest: EyeBreakPlugin.manifest, host: host, store: InMemoryStore()))
      let eye = try #require(plugin.model)
      let movement = try #require(plugin.movementModel)

      assertFits(BreaksView(eye: eye, movement: movement))
      assertFits(MovementView(model: movement))

      movement.startReminders()
      assertFits(MovementView(model: movement))
      movement.remindNow()
      assertFits(MovementView(model: movement))
      assertFits(BreaksView(eye: eye, movement: movement))
      eye.startTimer()
      eye.takeBreakNow()
      assertFits(BreaksView(eye: eye, movement: movement))
      plugin.stop()
    }
  }
#endif
