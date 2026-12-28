import Foundation
import Testing

@testable import PluginEyeBreak

@Suite("Movement scheduler")
struct MovementSchedulerTests {
  private let utc = MovementTestDates.calendar()
  private let start = MovementTestDates.monday10  // Monday 2026-12-28 10:00Z
  private var configuration = MovementConfiguration()
  private let minute: TimeInterval = 60

  private func at(_ minutes: Double) -> Date {
    start.addingTimeInterval(minutes * 60)
  }

  private func started(
    reasons: Set<EyeBreakPauseReason> = [],
    configuration: MovementConfiguration? = nil
  ) -> MovementScheduler {
    var scheduler = MovementScheduler()
    let config = configuration ?? self.configuration
    scheduler.setPauseReasons(reasons, at: start, configuration: config, calendar: utc)
    scheduler.start(at: start, configuration: config, calendar: utc)
    return scheduler
  }

  private func due(_ scheduler: inout MovementScheduler, at minutes: Double = 45) {
    let result = scheduler.advance(at: at(minutes), configuration: configuration, calendar: utc)
    #expect(result == .reminderDue)
  }

  @Test("Start arms one interval away")
  func startArms() {
    let scheduler = started()
    #expect(scheduler.state == .waiting(nextAt: at(45)))
    #expect(scheduler.state.nextWakeDate == at(45))
  }

  @Test("Start while paused stays paused with the whole interval")
  func startWhilePaused() {
    let scheduler = started(reasons: [.activeCall])
    #expect(scheduler.state == .paused(remaining: 45 * minute, reasons: [.activeCall]))
    #expect(scheduler.state.nextWakeDate == nil)
  }

  @Test("Advance does nothing early, shows the reminder on time and expires it by itself")
  func dueAndExpire() {
    var scheduler = started()
    let r1 = scheduler.advance(at: at(44), configuration: configuration, calendar: utc)
    #expect(r1 == .none)
    due(&scheduler)
    guard case .due(let prompt, let shownAt, let dismissAt) = scheduler.state else {
      Issue.record("Expected a due reminder")
      return
    }
    #expect(prompt.kind == .stand)
    #expect(shownAt == at(45))
    #expect(dismissAt == at(47))
    #expect(scheduler.state.nextWakeDate == at(47))

    let r2 = scheduler.advance(at: at(47), configuration: configuration, calendar: utc)
    #expect(r2 == .reminderExpired)
    #expect(scheduler.state == .waiting(nextAt: at(47 + 45)))
  }

  @Test("Done arms a full interval and is refused when nothing is due")
  func done() {
    var scheduler = started()
    let r3 = scheduler.done(at: at(1), configuration: configuration, calendar: utc)
    #expect(!r3)
    due(&scheduler)
    let r4 = scheduler.done(at: at(46), configuration: configuration, calendar: utc)
    #expect(r4)
    #expect(scheduler.state == .waiting(nextAt: at(46 + 45)))
  }

  @Test("Snooze accepts only 5 or 10 minutes, and only while a reminder is due")
  func snoozeRules() {
    var scheduler = started()
    let r5 = scheduler.snooze(minutes: 5, at: at(1), configuration: configuration, calendar: utc)
    #expect(!r5)
    due(&scheduler)
    for refused in [0, 1, 7, 15, -5] {
      let r6 = scheduler.snooze(
        minutes: refused, at: at(46), configuration: configuration, calendar: utc)
      #expect(!r6)
      #expect(scheduler.state.isDue)
    }
    let r7 = scheduler.snooze(minutes: 10, at: at(46), configuration: configuration, calendar: utc)
    #expect(r7)
    #expect(scheduler.state == .waiting(nextAt: at(56)))

    due(&scheduler, at: 56)
    let r8 = scheduler.snooze(minutes: 5, at: at(57), configuration: configuration, calendar: utc)
    #expect(r8)
    #expect(scheduler.state == .waiting(nextAt: at(62)))
  }

  @Test("A snooze that lands after closing waits for the next working day")
  func snoozeRespectsWorkingHours() {
    var config = configuration
    config.workingHours = MovementWorkingHours(
      isEnabled: true, startMinute: 9 * 60, endMinute: 17 * 60)
    var scheduler = MovementScheduler()
    let lateStart = MovementTestDates.date(2026, 12, 28, 16, 0)
    scheduler.start(at: lateStart, configuration: config, calendar: utc)
    // 16:45 is inside the window.
    #expect(scheduler.state == .waiting(nextAt: MovementTestDates.date(2026, 12, 28, 16, 45)))
    _ = scheduler.advance(
      at: MovementTestDates.date(2026, 12, 28, 16, 45), configuration: config, calendar: utc)
    #expect(scheduler.state.isDue)
    let r9 = scheduler.snooze(
      minutes: 10, at: MovementTestDates.date(2026, 12, 28, 16, 55), configuration: config,
      calendar: utc)
    #expect(r9)
    // 17:05 is after closing: tomorrow 09:00 + 45 min.
    #expect(scheduler.state == .waiting(nextAt: MovementTestDates.date(2026, 12, 29, 9, 45)))
  }

  @Test("Remind now works only while armed")
  func remindNow() {
    var scheduler = MovementScheduler()
    let r10 = scheduler.remindNow(at: start, configuration: configuration)
    #expect(!r10)
    scheduler.start(at: start, configuration: configuration, calendar: utc)
    let r11 = scheduler.remindNow(at: at(1), configuration: configuration)
    #expect(r11)
    #expect(scheduler.state.isDue)
    let r12 = scheduler.remindNow(at: at(2), configuration: configuration)
    #expect(!r12)

    var paused = started(reasons: [.screenLocked])
    let r13 = paused.remindNow(at: at(1), configuration: configuration)
    #expect(!r13)
  }

  @Test("A short call keeps the remaining time; a very short rest gets a minute of grace")
  func pauseKeepsRemaining() {
    var scheduler = started()
    scheduler.setPauseReasons(
      [.activeCall], at: at(10), configuration: configuration, calendar: utc)
    #expect(scheduler.state == .paused(remaining: 35 * minute, reasons: [.activeCall]))
    scheduler.setPauseReasons([], at: at(50), configuration: configuration, calendar: utc)
    #expect(scheduler.state == .waiting(nextAt: at(50 + 35)))

    var nearlyDue = started()
    nearlyDue.setPauseReasons(
      [.activeCall], at: at(44.9), configuration: configuration, calendar: utc)
    nearlyDue.setPauseReasons([], at: at(60), configuration: configuration, calendar: utc)
    #expect(nearlyDue.state == .waiting(nextAt: at(61)))
  }

  @Test("A pause never keeps more than one interval, even when the armed date waits for tomorrow")
  func pauseCapsRemaining() {
    var config = configuration
    config.workingHours = MovementWorkingHours(
      isEnabled: true, startMinute: 9 * 60, endMinute: 17 * 60)
    var scheduler = MovementScheduler()
    let evening = MovementTestDates.date(2026, 12, 28, 18, 0)
    scheduler.start(at: evening, configuration: config, calendar: utc)
    #expect(scheduler.state == .waiting(nextAt: MovementTestDates.date(2026, 12, 29, 9, 45)))
    scheduler.setPauseReasons(
      [.activeCall], at: evening, configuration: config, calendar: utc)
    #expect(scheduler.state == .paused(remaining: 45 * minute, reasons: [.activeCall]))
  }

  @Test("Lock or sleep of ten minutes or more counts as having moved: the interval restarts")
  func awayResetsInterval() {
    for reason in [EyeBreakPauseReason.screenLocked, .systemSleep] {
      var scheduler = started()
      scheduler.setPauseReasons(
        [reason], at: at(30), configuration: configuration, calendar: utc)
      scheduler.setPauseReasons([], at: at(40), configuration: configuration, calendar: utc)
      #expect(scheduler.state == .waiting(nextAt: at(40 + 45)))
    }
  }

  @Test("A short lock keeps the remaining time; a long call does not reset it")
  func awayRules() {
    var shortLock = started()
    shortLock.setPauseReasons(
      [.screenLocked], at: at(30), configuration: configuration, calendar: utc)
    shortLock.setPauseReasons([], at: at(35), configuration: configuration, calendar: utc)
    #expect(shortLock.state == .waiting(nextAt: at(35 + 15)))

    var longCall = started()
    longCall.setPauseReasons(
      [.activeCall], at: at(10), configuration: configuration, calendar: utc)
    longCall.setPauseReasons([], at: at(100), configuration: configuration, calendar: utc)
    #expect(longCall.state == .waiting(nextAt: at(100 + 35)))

    var userPause = started()
    userPause.setPauseReasons([.user], at: at(10), configuration: configuration, calendar: utc)
    userPause.setPauseReasons([], at: at(200), configuration: configuration, calendar: utc)
    #expect(userPause.state == .waiting(nextAt: at(200 + 35)))
  }

  @Test("Several reasons hold the pause until the last one clears")
  func multiReason() {
    var scheduler = started()
    scheduler.setPauseReasons(
      [.activeCall], at: at(5), configuration: configuration, calendar: utc)
    scheduler.setPauseReasons(
      [.activeCall, .screenLocked], at: at(6), configuration: configuration, calendar: utc)
    scheduler.setPauseReasons(
      [.screenLocked], at: at(30), configuration: configuration, calendar: utc)
    #expect(scheduler.state == .paused(remaining: 40 * minute, reasons: [.screenLocked]))
    // The lock began inside the episode, so the whole episode counts as away.
    scheduler.setPauseReasons([], at: at(40), configuration: configuration, calendar: utc)
    #expect(scheduler.state == .waiting(nextAt: at(40 + 45)))
  }

  @Test("A reminder on screen is withdrawn by a pause and returns shortly after")
  func pauseWithdrawsReminder() {
    var scheduler = started()
    due(&scheduler)
    scheduler.setPauseReasons(
      [.activeCall], at: at(46), configuration: configuration, calendar: utc)
    #expect(scheduler.state == .paused(remaining: 60, reasons: [.activeCall]))
    scheduler.setPauseReasons([], at: at(50), configuration: configuration, calendar: utc)
    #expect(scheduler.state == .waiting(nextAt: at(51)))
  }

  @Test("Pause reasons recorded while idle apply to the next start; stop keeps them")
  func idleRecordsReasons() {
    var scheduler = MovementScheduler()
    scheduler.setPauseReasons(
      [.systemSleep], at: start, configuration: configuration, calendar: utc)
    #expect(scheduler.state == .idle)
    scheduler.start(at: start, configuration: configuration, calendar: utc)
    #expect(scheduler.state == .paused(remaining: 45 * minute, reasons: [.systemSleep]))
    scheduler.stop()
    #expect(scheduler.state == .idle)
    #expect(scheduler.pauseReasons == [.systemSleep])
  }

  @Test("A date that falls outside the window after a time zone change is moved, not shown")
  func advanceOutsideWindow() {
    var config = configuration
    config.workingHours = MovementWorkingHours(
      isEnabled: true, startMinute: 9 * 60, endMinute: 17 * 60)
    var scheduler = MovementScheduler()
    scheduler.start(
      at: MovementTestDates.date(2026, 12, 28, 15, 30), configuration: config, calendar: utc)
    let tokyo = MovementTestDates.calendar("Asia/Tokyo")
    // 16:15Z is 01:15 Tuesday in Tokyo: closed.
    let result = scheduler.advance(
      at: MovementTestDates.date(2026, 12, 28, 16, 15), configuration: config, calendar: tokyo)
    #expect(result == .none)
    #expect(!scheduler.state.isDue)
    #expect(scheduler.state == .waiting(nextAt: MovementTestDates.date(2026, 12, 29, 0, 45)))
  }

  @Test("Refit moves an armed date that left the window; a date inside stays")
  func refit() {
    var config = configuration
    config.workingHours = MovementWorkingHours(
      isEnabled: true, startMinute: 9 * 60, endMinute: 17 * 60)
    var scheduler = MovementScheduler()
    scheduler.start(
      at: MovementTestDates.date(2026, 12, 28, 15, 30), configuration: config, calendar: utc)
    scheduler.refit(configuration: config, calendar: utc)
    #expect(scheduler.state == .waiting(nextAt: MovementTestDates.date(2026, 12, 28, 16, 15)))
    scheduler.refit(configuration: config, calendar: MovementTestDates.calendar("Asia/Tokyo"))
    #expect(scheduler.state == .waiting(nextAt: MovementTestDates.date(2026, 12, 29, 0, 45)))
  }

  @Test("Restart after an interval change re-arms from now; paused keeps the new length")
  func restart() {
    var scheduler = started()
    var changed = configuration
    changed.intervalMinutes = 20
    scheduler.restart(at: at(5), configuration: changed, calendar: utc)
    #expect(scheduler.state == .waiting(nextAt: at(25)))

    var paused = started(reasons: [.user])
    paused.restart(at: at(5), configuration: changed, calendar: utc)
    #expect(paused.state == .paused(remaining: 20 * minute, reasons: [.user]))
  }

  @Test("Rotation advances across reminders")
  func rotationAcrossReminders() {
    var scheduler = started()
    var kinds: [MovementKind] = []
    var time = 45.0
    for _ in 0..<4 {
      due(&scheduler, at: time)
      if case .due(let prompt, _, _) = scheduler.state { kinds.append(prompt.kind) }
      _ = scheduler.done(at: at(time), configuration: configuration, calendar: utc)
      time += 45
    }
    #expect(kinds == [.stand, .stretch, .walk, .water])
  }
}

@Suite("Eye Break environment")
struct MovementEnvironmentTests {
  @Test("Events map to the shared pause reasons")
  func mapping() {
    var environment = EyeBreakEnvironment()
    #expect(environment.pauseReasons.isEmpty)
    #expect(environment.apply(.screenLocked) == .paused(.screenLocked))
    #expect(environment.apply(.callStarted) == .paused(.activeCall))
    #expect(environment.apply(.systemWillSleep) == .paused(.systemSleep))
    #expect(environment.pauseReasons == [.screenLocked, .activeCall, .systemSleep])
    #expect(environment.apply(.clockChanged) == .none)
    #expect(environment.apply(.callEnded) == .resumed(.activeCall))
    #expect(environment.apply(.screenUnlocked) == .resumed(.screenLocked))
    #expect(environment.apply(.systemDidWake) == .resumed(.systemSleep))
    #expect(environment.pauseReasons.isEmpty)
  }
}
