import Foundation
import NotchPluginSDK
import Synchronization
import Testing

@MainActor
struct NotchClockTests {
  @Test func systemClockProvidesReasonableNowUptimeAndCalendar() async throws {
    let beforeDate = Date()
    let clock = NotchClock.system
    let firstNow = clock.now()
    let firstUptime = clock.uptime()
    let cal = clock.calendar()
    try await clock.sleep(for: .milliseconds(5))
    let secondUptime = clock.uptime()
    let afterDate = Date()

    #expect(firstNow >= beforeDate)
    #expect(firstNow <= afterDate)
    #expect(firstUptime >= 0)
    #expect(secondUptime >= firstUptime)
    #expect(cal.identifier == Calendar.autoupdatingCurrent.identifier)
  }

  @Test func suspendingClockProvidesPositiveMonotonicUptime() {
    let clock = NotchClock.suspending
    let first = clock.uptime()
    let second = clock.uptime()
    #expect(first > 0)
    #expect(second >= first)
  }

  @Test func customFakeInvokesNowUptimeCalendarAndSleepOverloads() async throws {
    let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)
    var fixedCalendar = Calendar(identifier: .gregorian)
    fixedCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let recordedSleeps = Mutex<[TimeInterval]>([])
    let calendarCopy = fixedCalendar

    let clock = NotchClock(
      now: { fixedDate },
      uptime: { 42.5 },
      calendar: { calendarCopy },
      sleep: { seconds in
        recordedSleeps.withLock { $0.append(seconds) }
      }
    )

    #expect(clock.now() == fixedDate)
    #expect(clock.uptime() == 42.5)
    #expect(clock.calendar().timeZone == TimeZone(secondsFromGMT: 0))

    try await clock.sleep(1.25)
    try await clock.sleep(for: .milliseconds(250))

    let sleeps = recordedSleeps.withLock { $0 }
    #expect(sleeps.count == 2)
    #expect(sleeps[0] == 1.25)
    #expect(abs(sleeps[1] - 0.25) < 0.000_001)
  }

  @Test func sleepPropagatesCancellation() async {
    let started = Mutex(false)
    let task = Task { @MainActor in
      let clock = NotchClock(
        sleep: { seconds in
          started.withLock { $0 = true }
          try await Task.sleep(for: .seconds(seconds), clock: .continuous)
        }
      )
      do {
        try await clock.sleep(for: .seconds(60))
        return false
      } catch is CancellationError {
        return true
      } catch {
        return false
      }
    }

    while !started.withLock({ $0 }) {
      await Task.yield()
    }
    task.cancel()
    let wasCancelled = await task.value
    #expect(wasCancelled)
  }

  @Test func systemSleepPropagatesCancellation() async {
    let task = Task { @MainActor in
      do {
        try await NotchClock.system.sleep(60)
        return false
      } catch is CancellationError {
        return true
      } catch {
        return false
      }
    }
    await Task.yield()
    task.cancel()
    let wasCancelled = await task.value
    #expect(wasCancelled)
  }
}
