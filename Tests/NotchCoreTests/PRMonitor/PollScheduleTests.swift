import Foundation
import Testing

@testable import PluginGitPRMonitor

struct PollScheduleTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func successDelay(_ limit: RateLimit?, interval: TimeInterval = 60) -> TimeInterval? {
    PollSchedule.delay(after: .success(limit), interval: interval, now: now)
  }

  private func failureDelay(
    _ error: PRMonitorError, failures: Int = 1, interval: TimeInterval = 60
  ) -> TimeInterval? {
    PollSchedule.delay(
      after: .failure(error, consecutiveFailures: failures), interval: interval, now: now)
  }

  // MARK: Success

  @Test func successWithoutRateLimitUsesInterval() {
    #expect(successDelay(nil, interval: 120) == 120)
  }

  @Test func successWithPlentyRemainingUsesInterval() {
    let limit = RateLimit(remaining: 4500, resetAt: now.addingTimeInterval(600))
    #expect(successDelay(limit, interval: 120) == 120)
  }

  @Test func successNearTheLimitWaitsForReset() {
    let limit = RateLimit(
      remaining: PollSchedule.rateLimitReserve, resetAt: now.addingTimeInterval(600))
    #expect(successDelay(limit, interval: 60) == 601)
  }

  @Test func successNearTheLimitWithPastResetUsesInterval() {
    let limit = RateLimit(remaining: 0, resetAt: now.addingTimeInterval(-100))
    #expect(successDelay(limit, interval: 60) == 60)
  }

  @Test func successNearTheLimitWithFarResetIsCapped() {
    let limit = RateLimit(remaining: 0, resetAt: now.addingTimeInterval(10 * 3600))
    #expect(successDelay(limit, interval: 60) == PollSchedule.maximumRateLimitWait)
  }

  @Test func successNearTheLimitNeverWaitsLessThanInterval() {
    let limit = RateLimit(remaining: 1, resetAt: now.addingTimeInterval(10))
    #expect(successDelay(limit, interval: 300) == 300)
  }

  // MARK: Stop

  @Test(arguments: [PRMonitorError.missingToken, .unauthorized, .invalidBaseURL])
  func authenticationErrorsStopPolling(error: PRMonitorError) {
    #expect(failureDelay(error, failures: 1) == nil)
    #expect(failureDelay(error, failures: 9) == nil)
  }

  // MARK: Rate limited

  @Test func rateLimitedWaitsUntilReset() {
    let error = PRMonitorError.rateLimited(until: now.addingTimeInterval(90))
    #expect(failureDelay(error, interval: 60) == 91)
  }

  @Test func rateLimitedWithoutResetWaitsFiveMinutes() {
    #expect(failureDelay(.rateLimited(until: nil), interval: 60) == 300)
    #expect(failureDelay(.rateLimited(until: nil), interval: 600) == 600)
  }

  @Test func rateLimitedInThePastUsesInterval() {
    let error = PRMonitorError.rateLimited(until: now.addingTimeInterval(-30))
    #expect(failureDelay(error, interval: 60) == 60)
  }

  @Test func rateLimitedFarFutureIsCapped() {
    let error = PRMonitorError.rateLimited(until: now.addingTimeInterval(24 * 3600))
    #expect(failureDelay(error, interval: 60) == PollSchedule.maximumRateLimitWait)
  }

  // MARK: Backoff

  @Test(arguments: [
    PRMonitorError.network,
    .server(status: 500, message: ""),
    .forbidden,
    .notFound,
    .unreadableResponse,
  ])
  func genericFailuresBackOffExponentially(error: PRMonitorError) {
    let expected: [TimeInterval] = [60, 120, 240, 480, 900]
    for (index, delay) in expected.enumerated() {
      #expect(failureDelay(error, failures: index + 1, interval: 60) == delay)
    }
  }

  @Test func backoffNeverDropsBelowInterval() {
    #expect(failureDelay(.network, failures: 0, interval: 60) == 60)
    #expect(failureDelay(.network, failures: 1, interval: 3600) == 3600)
  }

  @Test func hugeFailureCountDoesNotOverflow() {
    #expect(failureDelay(.network, failures: 1_000, interval: 60) == PollSchedule.maximumBackoff)
    #expect(
      failureDelay(.network, failures: Int.max, interval: 60) == PollSchedule.maximumBackoff)
  }

  @Test func intervalLargerThanBackoffIsKept() {
    #expect(failureDelay(.network, failures: 1, interval: 3600) == 3600)
    #expect(failureDelay(.network, failures: 50, interval: 3600) == 3600)
  }
}
