import Foundation
import NotchCore
import NotchPluginSDK
import Synchronization
import Testing

@testable import PluginEyeBreak

@MainActor
final class EyeBreakFakeHost: PluginHost {
  var activities: [String: LiveActivity] = [:]
  var commands: [PluginCommand] = []

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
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
final class EyeBreakFakeObserver: EyeBreakActivityObserver {
  private(set) var attachCount = 0
  private(set) var detachCount = 0
  private(set) var isAttached = false
  private var onEvent: (@MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void)?

  func attach(onEvent: @escaping @MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void) {
    attachCount += 1
    isAttached = true
    self.onEvent = onEvent
  }

  func detach() {
    detachCount += 1
    isAttached = false
    onEvent = nil
  }

  func emit(_ event: EyeBreakEnvironmentEvent) {
    onEvent?(event)
  }
}

/// Lets a test change the time zone while the clock's `calendar` closure stays `Sendable`.
final class EyeBreakCalendarBox: Sendable {
  private let storage: Mutex<Calendar>

  init(_ calendar: Calendar) {
    storage = Mutex(calendar)
  }

  var value: Calendar {
    get { storage.withLock { $0 } }
    set { storage.withLock { $0 = newValue } }
  }
}

@MainActor
final class EyeBreakFakeClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now: Date
  private let calendarBox: EyeBreakCalendarBox
  var calendar: Calendar {
    get { calendarBox.value }
    set { calendarBox.value = newValue }
  }
  private var sleepers: [UUID: Sleeper] = [:]

  var sleeperCount: Int { sleepers.count }

  init(
    now: Date,
    calendar: Calendar = {
      var cal = Calendar(identifier: .gregorian)
      cal.timeZone = TimeZone(identifier: "UTC")!
      return cal
    }()
  ) {
    self.now = now
    self.calendarBox = EyeBreakCalendarBox(calendar)
  }

  var clock: EyeBreakClock {
    EyeBreakClock(
      now: { self.now },
      calendar: { [calendarBox] in calendarBox.value },
      sleep: { try await self.sleep($0) }
    )
  }

  /// Moves the wall clock without waking sleepers, like a manual change or NTP step.
  func jump(to date: Date) {
    now = date
  }

  func advance(by seconds: TimeInterval) async {
    await EyeBreakTestSupport.settle()
    now = now.addingTimeInterval(seconds)
    let due = sleepers.filter { $0.value.deadline <= now }
    for (id, sleeper) in due {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await EyeBreakTestSupport.settle()
  }

  private func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = now.addingTimeInterval(interval)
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

enum EyeBreakTestSupport {
  @MainActor
  static func settle() async {
    for _ in 0..<20 { await Task.yield() }
    for _ in 0..<3 {
      try? await Task.sleep(for: .milliseconds(1))
      for _ in 0..<20 { await Task.yield() }
    }
  }
}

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
