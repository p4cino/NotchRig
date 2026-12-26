import Foundation

/// How one poll of one provider ended, for deciding when the next one runs.
enum QuotaPollOutcome: Sendable {
  case success
  /// `consecutiveFailures` counts this one.
  case failure(QuotaError, consecutiveFailures: Int)
}

/// Decides the delay before a provider's next poll. Pure, so it is tested without a clock.
enum QuotaPollSchedule {
  static let maximumBackoff: TimeInterval = 3600
  /// A service that asks for a longer pause than this is asked again after it.
  static let maximumRateLimitWait: TimeInterval = 6 * 3600
  static let unknownRateLimitWait: TimeInterval = 15 * 60

  /// Seconds to wait, or `nil` to stop until the user acts: retrying cannot fix a missing or
  /// rejected key and would only add failed requests.
  static func delay(after outcome: QuotaPollOutcome, interval: TimeInterval, now: Date)
    -> TimeInterval?
  {
    switch outcome {
    case .success:
      return interval
    case .failure(let error, let failures):
      if error.needsUserAction { return nil }
      switch error {
      case .rateLimited(let until):
        guard let until else { return max(interval, unknownRateLimitWait) }
        return max(interval, min(until.timeIntervalSince(now) + 1, maximumRateLimitWait))
      case .noData:
        // Nothing is wrong, there is just nothing to read yet.
        return interval
      default:
        let exponent = Double(min(max(failures - 1, 0), 10))
        return max(interval, min(interval * pow(2, exponent), maximumBackoff))
      }
    }
  }
}
