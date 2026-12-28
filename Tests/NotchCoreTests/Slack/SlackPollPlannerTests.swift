import Foundation
import Testing

@testable import PluginSlack

private let now = Date(timeIntervalSince1970: 1_800_000_000)

struct SlackPollPlannerTests {
  @Test func intervals() {
    func interval(token: Bool = true, halted: Bool = false, tab: Bool, alerts: Bool)
      -> TimeInterval?
    {
      SlackPollPlanner.interval(
        hasToken: token, isHalted: halted, isTabVisible: tab, alertsEnabled: alerts)
    }
    #expect(interval(tab: true, alerts: false) == 30)
    #expect(interval(tab: true, alerts: true) == 30)
    #expect(interval(tab: false, alerts: true) == 120)
    #expect(interval(tab: false, alerts: false) == nil)
    #expect(interval(token: false, tab: true, alerts: true) == nil)
    #expect(interval(halted: true, tab: true, alerts: true) == nil)
  }

  @Test func theFirstPollIsImmediate() {
    #expect(SlackPollPlanner.initialDelay(lastPoll: nil, now: now, interval: 30) == 0)
    #expect(SlackPollPlanner.initialDelay(lastPoll: nil, now: now, interval: 120) == 0)
  }

  @Test func reopeningTheTabSoonAfterAPollWaitsTenSeconds() {
    let recent = now.addingTimeInterval(-3)
    #expect(SlackPollPlanner.initialDelay(lastPoll: recent, now: now, interval: 30) == 7)
    #expect(
      SlackPollPlanner.initialDelay(lastPoll: now.addingTimeInterval(-60), now: now, interval: 30)
        == 0)
  }

  @Test func closingTheTabDoesNotBurstTheBackgroundPoll() {
    let recent = now.addingTimeInterval(-20)
    #expect(SlackPollPlanner.initialDelay(lastPoll: recent, now: now, interval: 120) == 100)
    #expect(
      SlackPollPlanner.initialDelay(lastPoll: now.addingTimeInterval(-500), now: now, interval: 120)
        == 0)
    // A clock that was set back never stretches the wait past the spacing.
    let future = now.addingTimeInterval(86_400)
    #expect(SlackPollPlanner.initialDelay(lastPoll: future, now: now, interval: 120) == 120)
    #expect(SlackPollPlanner.initialDelay(lastPoll: future, now: now, interval: 30) == 10)
  }

  @Test func successKeepsTheInterval() {
    #expect(SlackPollPlanner.delay(after: .success, interval: 30, now: now) == 30)
    #expect(SlackPollPlanner.delay(after: .success, interval: 120, now: now) == 120)
  }

  @Test func problemsOnlyTheUserCanFixStopPolling() {
    for error in [
      SlackError.missingToken, .keychain, .unauthorized, .missingScope, .forbidden, .blockedRequest,
    ] {
      #expect(
        SlackPollPlanner.delay(
          after: .failure(error, consecutiveFailures: 1), interval: 30, now: now) == nil, "\(error)"
      )
    }
  }

  @Test func rateLimitsHonourRetryAfter() {
    func delay(_ until: Date?, interval: TimeInterval = 30) -> TimeInterval? {
      SlackPollPlanner.delay(
        after: .failure(.rateLimited(until: until), consecutiveFailures: 1), interval: interval,
        now: now)
    }
    #expect(delay(now.addingTimeInterval(90)) == 91)
    #expect(delay(now.addingTimeInterval(5)) == 30, "never sooner than the interval")
    #expect(delay(now.addingTimeInterval(1_000_000)) == 3_600)
    #expect(delay(nil) == 60)
    #expect(delay(now.addingTimeInterval(-50)) == 30)
  }

  @Test func transientFailuresBackOffExponentiallyAndStop() {
    func delay(_ failures: Int, interval: TimeInterval = 30) -> TimeInterval? {
      SlackPollPlanner.delay(
        after: .failure(.network, consecutiveFailures: failures), interval: interval, now: now)
    }
    #expect(delay(1) == 30)
    #expect(delay(2) == 60)
    #expect(delay(3) == 120)
    #expect(delay(4) == 240)
    #expect(delay(5) == 480)
    #expect(delay(6) == 900)
    #expect(delay(50) == 900)
    #expect(delay(0) == 30)
    #expect(
      SlackPollPlanner.delay(
        after: .failure(.server(status: 500), consecutiveFailures: 2), interval: 120, now: now)
        == 240)
  }

  @Test func anAlertIsDueOnlyForAnUnannouncedUnreadMentionWhileTheTabIsClosed() {
    func alert(
      _ unread: [Double], announced: Double = 0, enabled: Bool = true, visible: Bool = false
    ) -> SlackPollPlanner.Alert? {
      SlackPollPlanner.alert(
        unreadTimestamps: unread, announcedUpTo: announced, alertsEnabled: enabled,
        isTabVisible: visible)
    }
    #expect(alert([10, 20, 15]) == .init(unreadCount: 3, newest: 20))
    #expect(alert([]) == nil)
    #expect(alert([10], enabled: false) == nil)
    #expect(alert([10], visible: true) == nil)
    #expect(alert([10, 20], announced: 20) == nil, "announced once, not again")
    #expect(alert([10, 20, 30], announced: 20) == .init(unreadCount: 3, newest: 30))
  }
}
