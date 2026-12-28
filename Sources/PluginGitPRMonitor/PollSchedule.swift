import Foundation

/// How one poll ended, for deciding when the next one runs.
enum PollOutcome: Sendable {
  case success(RateLimit?)
  /// `consecutiveFailures` counts this one.
  case failure(PRMonitorError, consecutiveFailures: Int)
}

/// Decides the delay before the next poll. Pure, so it is tested without a clock.
enum PollSchedule {
  /// Below this many remaining requests the monitor waits for the limit to reset.
  static let rateLimitReserve = 5
  static let maximumBackoff: TimeInterval = 15 * 60
  /// GitHub's primary limit resets hourly.
  static let maximumRateLimitWait: TimeInterval = 3601
  static let unknownRateLimitWait: TimeInterval = 5 * 60

  /// Seconds to wait, or `nil` to stop until the user acts: retrying cannot fix a missing or
  /// rejected token and would only add failed requests.
  static func delay(after outcome: PollOutcome, interval: TimeInterval, now: Date) -> TimeInterval?
  {
    switch outcome {
    case .success(let limit):
      guard let limit, limit.remaining <= rateLimitReserve else { return interval }
      return max(interval, min(limit.resetAt.timeIntervalSince(now) + 1, maximumRateLimitWait))
    case .failure(let error, let failures):
      switch error {
      case .missingToken, .unauthorized, .keychain, .invalidBaseURL, .invalidRepositories:
        return nil
      case .rateLimited(let until):
        guard let until else { return max(interval, unknownRateLimitWait) }
        return max(interval, min(until.timeIntervalSince(now) + 1, maximumRateLimitWait))
      case .forbidden, .notFound, .server, .network, .unreadableResponse:
        let exponent = Double(min(max(failures - 1, 0), 10))
        return max(interval, min(interval * pow(2, exponent), maximumBackoff))
      }
    }
  }
}
