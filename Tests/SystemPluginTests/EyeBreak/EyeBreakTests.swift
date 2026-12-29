import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginEyeBreak

@Suite("PluginEyeBreak")
struct EyeBreakTests {
  private static func utcCalendar() -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    return cal
  }

  private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int)
    -> Date
  {
    utcCalendar().date(
      from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
  }

  @Test(
    "Idle has zero sleeping task; 20-20-20 cycle completes and publishes Live Activity only during break"
  )
  @MainActor
  func fullCycleAndZeroIdlePolling() async {
    let host = EyeBreakFakeHost()
    let context = PluginContext(
      manifest: EyeBreakPlugin.manifest, host: host, store: InMemoryStore())
    let observer = EyeBreakFakeObserver()
    let clock = EyeBreakFakeClock(now: Self.date(2026, 12, 26, 10, 0))
    let plugin = EyeBreakPlugin(observer: observer, clock: clock.clock)

    plugin.start(context: context)
    #expect(observer.isAttached)
    #expect(clock.sleeperCount == 0)
    #expect(host.activities.isEmpty)

    guard let model = plugin.model else {
      Issue.record("Model missing after start")
      return
    }
    model.startTimer()
    await EyeBreakTestSupport.settle()
    #expect(clock.sleeperCount == 1)
    #expect(host.activities.isEmpty)

    // Advance 20 minutes -> break becomes due & Live Activity published.
    await clock.advance(by: 20 * 60)
    #expect(model.state.isBreakDue)
    #expect(host.activities[EyeBreakModel.activityKey] != nil)
    #expect(host.activities[EyeBreakModel.activityKey]?.action?.commandKey == "eye-break.skip")
    #expect(clock.sleeperCount == 1)

    // Advance 20 seconds -> break completes, next work cycle starts, Live Activity cleared.
    await clock.advance(by: 20)
    #expect(!model.state.isBreakDue)
    #expect(model.screenTime.completedBreaks == 1)
    #expect(host.activities.isEmpty)
    #expect(clock.sleeperCount == 1)

    plugin.stop()
    await EyeBreakTestSupport.settle()
    #expect(!observer.isAttached)
    #expect(observer.detachCount == 1)
    #expect(clock.sleeperCount == 0)
    #expect(host.commands.isEmpty)
    #expect(host.activities.isEmpty)
  }

  @Test("Multi-reason pause keeps countdown paused until call, lock, and sleep all clear")
  @MainActor
  func multiReasonPause() async {
    let host = EyeBreakFakeHost()
    let context = PluginContext(
      manifest: EyeBreakPlugin.manifest, host: host, store: InMemoryStore())
    let observer = EyeBreakFakeObserver()
    let clock = EyeBreakFakeClock(now: Self.date(2026, 12, 26, 10, 0))
    let model = EyeBreakModel(context: context, observer: observer, clock: clock.clock)

    model.startTimer()
    await clock.advance(by: 5 * 60)
    #expect(clock.sleeperCount == 1)

    // Lock screen and start a call.
    observer.emit(.screenLocked)
    observer.emit(.callStarted)
    await EyeBreakTestSupport.settle()
    #expect(clock.sleeperCount == 0)
    #expect(model.activePauseReasons == [.screenLocked, .activeCall])

    // Unlocking during an active call must stay paused.
    observer.emit(.screenUnlocked)
    await EyeBreakTestSupport.settle()
    #expect(clock.sleeperCount == 0)
    #expect(model.activePauseReasons == [.activeCall])

    // Sleep & wake while still on call -> still paused.
    observer.emit(.systemWillSleep)
    observer.emit(.systemDidWake)
    await EyeBreakTestSupport.settle()
    #expect(clock.sleeperCount == 0)

    // Ending the call finally resumes with ~15 minutes left.
    observer.emit(.callEnded)
    await EyeBreakTestSupport.settle()
    #expect(clock.sleeperCount == 1)
    #expect(model.activePauseReasons.isEmpty)
    model.stop()
  }

  @Test("Snooze and Skip dismiss break-due Live Activity and schedule next wakeup")
  @MainActor
  func snoozeAndSkip() async {
    let host = EyeBreakFakeHost()
    let context = PluginContext(
      manifest: EyeBreakPlugin.manifest, host: host, store: InMemoryStore())
    let observer = EyeBreakFakeObserver()
    let clock = EyeBreakFakeClock(now: Self.date(2026, 12, 26, 10, 0))
    let model = EyeBreakModel(context: context, observer: observer, clock: clock.clock)

    model.takeBreakNow()
    await EyeBreakTestSupport.settle()
    #expect(model.state.isBreakDue)
    #expect(host.activities[EyeBreakModel.activityKey] != nil)

    model.snoozeBreak()
    await EyeBreakTestSupport.settle()
    #expect(!model.state.isBreakDue)
    #expect(host.activities.isEmpty)

    // Snooze is 5 minutes.
    await clock.advance(by: 5 * 60)
    #expect(model.state.isBreakDue)

    model.skipBreak()
    await EyeBreakTestSupport.settle()
    #expect(!model.state.isBreakDue)
    #expect(model.screenTime.skippedBreaks == 1)
    #expect(host.activities.isEmpty)
    model.stop()
  }

  @Test("ScreenTimeSummary resets cleanly at midnight and never credits sleep/lock gaps")
  func midnightRolloverAndSleepExclusion() {
    let cal = Self.utcCalendar()
    var summary = ScreenTimeSummary(at: Self.date(2026, 12, 26, 23, 50), calendar: cal)

    // 5 minutes awake -> 300s
    #expect(summary.activeSeconds(at: Self.date(2026, 12, 26, 23, 55), calendar: cal) == 300)

    // Lock at 23:55 -> sleeps across midnight until 08:00 next day.
    summary.endActiveSegment(at: Self.date(2026, 12, 26, 23, 55), calendar: cal)
    summary.recordCompletedBreak(at: Self.date(2026, 12, 26, 23, 55), calendar: cal)
    #expect(summary.completedBreaks == 1)

    // Wake next day -> 0s active (sleep not credited!) and break counters reset.
    summary.beginActiveSegment(at: Self.date(2026, 12, 27, 8, 0), calendar: cal)
    #expect(summary.completedBreaks == 0)
    #expect(summary.activeSeconds(at: Self.date(2026, 12, 27, 8, 0), calendar: cal) == 0)
    #expect(summary.activeSeconds(at: Self.date(2026, 12, 27, 8, 10), calendar: cal) == 600)

    // If unlocked continuously across midnight, credit only today's portion.
    var continuous = ScreenTimeSummary(at: Self.date(2026, 12, 26, 23, 50), calendar: cal)
    continuous.endActiveSegment(at: Self.date(2026, 12, 27, 0, 5), calendar: cal)
    #expect(continuous.activeSeconds(at: Self.date(2026, 12, 27, 0, 5), calendar: cal) == 300)

    // Negative clock rollback never produces negative seconds.
    #expect(continuous.activeSeconds(at: Self.date(2026, 12, 27, 0, 1), calendar: cal) == 300)
  }

  @Test("Locking during an active break cancels the break and ends the Live Activity")
  @MainActor
  func lockDuringBreakCancelsActivity() async {
    let host = EyeBreakFakeHost()
    let context = PluginContext(
      manifest: EyeBreakPlugin.manifest, host: host, store: InMemoryStore())
    let observer = EyeBreakFakeObserver()
    let clock = EyeBreakFakeClock(now: Self.date(2026, 12, 26, 10, 0))
    let model = EyeBreakModel(context: context, observer: observer, clock: clock.clock)

    model.takeBreakNow()
    await EyeBreakTestSupport.settle()
    #expect(model.state.isBreakDue)
    #expect(host.activities[EyeBreakModel.activityKey] != nil)

    observer.emit(.screenLocked)
    await EyeBreakTestSupport.settle()
    #expect(!model.state.isBreakDue)
    #expect(host.activities.isEmpty)
    #expect(clock.sleeperCount == 0)
    model.stop()
  }
}
