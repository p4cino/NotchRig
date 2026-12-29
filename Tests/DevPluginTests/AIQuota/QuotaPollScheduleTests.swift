import Foundation
import Testing

@testable import PluginAIQuota

struct QuotaPollScheduleTests {
  private func delay(_ outcome: QuotaPollOutcome, interval: TimeInterval = 300) -> TimeInterval? {
    QuotaPollSchedule.delay(after: outcome, interval: interval, now: quotaNow)
  }

  @Test func successWaitsTheInterval() {
    #expect(delay(.success) == 300)
    #expect(delay(.success, interval: 1800) == 1800)
  }

  @Test func errorsBackOffExponentiallyUpToAnHour() {
    let waits = (1...8).map { delay(.failure(.network, consecutiveFailures: $0)) }
    #expect(waits == [300, 600, 1200, 2400, 3600, 3600, 3600, 3600])
  }

  @Test func backoffNeverGoesBelowTheInterval() {
    #expect(delay(.failure(.network, consecutiveFailures: 1), interval: 3600) == 3600)
    #expect(delay(.failure(.unreadableResponse, consecutiveFailures: 0)) == 300)
  }

  @Test(arguments: [
    QuotaError.missingCredential, .keychain, .unauthorized, .notConfigured("x"), .blockedRequest,
    .accessDenied,
  ])
  func problemsOnlyTheUserCanFixStopPolling(_ error: QuotaError) {
    #expect(delay(.failure(error, consecutiveFailures: 1)) == nil)
  }

  @Test func rateLimitWaitsUntilTheServiceAnswersAgain() {
    let until = quotaNow.addingTimeInterval(1800)
    #expect(delay(.failure(.rateLimited(until: until), consecutiveFailures: 1)) == 1801)
  }

  @Test func rateLimitNeverShortensTheInterval() {
    let soon = quotaNow.addingTimeInterval(10)
    #expect(delay(.failure(.rateLimited(until: soon), consecutiveFailures: 1)) == 300)
    let past = quotaNow.addingTimeInterval(-500)
    #expect(delay(.failure(.rateLimited(until: past), consecutiveFailures: 1)) == 300)
  }

  @Test func rateLimitWithoutAnEndWaitsAQuarterOfAnHour() {
    #expect(delay(.failure(.rateLimited(until: nil), consecutiveFailures: 1)) == 900)
  }

  @Test func aVeryLongRateLimitIsCapped() {
    let until = quotaNow.addingTimeInterval(30 * 86_400)
    #expect(
      delay(.failure(.rateLimited(until: until), consecutiveFailures: 1))
        == QuotaPollSchedule.maximumRateLimitWait)
  }

  @Test func missingDataIsNotAnErrorToBackOffFrom() {
    #expect(delay(.failure(.noData("none"), consecutiveFailures: 9)) == 300)
  }
}
