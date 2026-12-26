import Foundation

/// The clock the model runs on, replaceable in tests.
struct WeatherClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  /// The continuous clock keeps counting while the Mac sleeps, so a refresh that came due during
  /// sleep happens right after waking, and only if the view is visible then.
  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), tolerance: .seconds(5), clock: .continuous) }
  )
}

/// When data is due, and how long to wait after a failure. Pure, so it is tested without a clock.
struct RefreshState: Sendable, Equatable {
  /// A forecast is refreshed at most this often.
  static let interval: TimeInterval = 30 * 60
  /// Between two attempts, whatever caused them. A cancelled attempt counts, so flipping tabs
  /// cannot become a burst of requests.
  static let minimumSpacing: TimeInterval = 60
  static let maximumBackoff: TimeInterval = 30 * 60
  /// A server that asks for a longer pause is asked again after this.
  static let maximumRateLimitWait: TimeInterval = 3600
  static let unknownRateLimitWait: TimeInterval = 5 * 60
  /// How far a stored time may lie in the future before the clock is assumed to have been set back.
  static let clockSkewTolerance: TimeInterval = 5 * 60
  /// Older data is not shown as weather any more: a day-old "current temperature" misleads even
  /// with its age next to it.
  static let maximumDataAge: TimeInterval = 24 * 60 * 60

  /// When the data on screen was fetched.
  var fetchedAt: Date?
  var lastAttemptAt: Date?
  var failures = 0
  var backoffUntil: Date?
  var rateLimitUntil: Date?

  /// Fresh means `0 <= age < interval`. A negative age (the clock moved back) is not fresh.
  static func isFresh(fetchedAt: Date, now: Date) -> Bool {
    let age = now.timeIntervalSince(fetchedAt)
    return age >= 0 && age < interval
  }

  /// When the data is next due, ignoring failures.
  func dueDate(now: Date) -> Date {
    guard let fetchedAt else { return now }
    if fetchedAt.timeIntervalSince(now) > Self.clockSkewTolerance { return now }
    return fetchedAt.addingTimeInterval(Self.interval)
  }

  /// The earliest moment the loop may ask the server again.
  ///
  /// A pause longer than any the plugin sets itself (the clock was moved back after it was
  /// recorded) is cut short, so a wrong clock cannot silence the plugin for hours.
  func nextAutomaticAttempt(now: Date) -> Date {
    var date = dueDate(now: now)
    let limit = now.addingTimeInterval(Self.maximumRateLimitWait)
    for gate in [backoffUntil, rateLimitUntil, spacingEnd(now: now)] {
      if let gate, gate > date { date = min(gate, limit) }
    }
    return date
  }

  /// A last attempt in the future means the clock moved back: no spacing is owed then.
  private func spacingEnd(now: Date) -> Date? {
    guard let lastAttemptAt, lastAttemptAt <= now else { return nil }
    return lastAttemptAt.addingTimeInterval(Self.minimumSpacing)
  }

  mutating func recordAttempt(at now: Date) {
    lastAttemptAt = now
  }

  mutating func recordSuccess(fetchedAt: Date) {
    self.fetchedAt = fetchedAt
    failures = 0
    backoffUntil = nil
    rateLimitUntil = nil
  }

  mutating func recordFailure(_ error: WeatherError, at now: Date) {
    failures += 1
    backoffUntil = now.addingTimeInterval(Self.backoff(failures: failures))
    if case .rateLimited(let until) = error {
      let wait = until.map { $0.timeIntervalSince(now) } ?? Self.unknownRateLimitWait
      rateLimitUntil = now.addingTimeInterval(
        min(max(wait, Self.minimumSpacing), Self.maximumRateLimitWait))
    }
  }

  /// The user asked to try again: the failure backoff ends. The spacing between attempts and a
  /// server's own request for a pause stay.
  mutating func clearBackoff() {
    backoffUntil = nil
  }

  /// 1, 2, 4, 8, 16 minutes, then 30.
  static func backoff(failures: Int) -> TimeInterval {
    let exponent = Double(min(max(failures - 1, 0), 10))
    return min(minimumSpacing * pow(2, exponent), maximumBackoff)
  }
}

/// What the view shows. Decided here, so that a stale value cannot be dressed up as a fresh one.
enum WeatherDisplay: Equatable, Sendable {
  enum Badge: Equatable, Sendable {
    /// The data is fresh.
    case none
    case refreshing
    /// Older than the refresh interval, and nothing has gone wrong yet (the next refresh is
    /// waiting for the view to be visible, or for the pause between attempts).
    case outdated
    case offline
    case failed(WeatherError)
  }

  case needsPlace
  case loading
  case error(WeatherError)
  case data(Forecast, fetchedAt: Date, badge: Badge)

  static func make(
    hasPlace: Bool, cache: CachedForecast?, failure: WeatherError?, isFetching: Bool, now: Date
  ) -> Self {
    guard hasPlace else { return .needsPlace }
    if let cache, now.timeIntervalSince(cache.fetchedAt) <= RefreshState.maximumDataAge {
      let badge: Badge
      if isFetching {
        badge = .refreshing
      } else if let failure {
        badge = failure.isOffline ? .offline : .failed(failure)
      } else if RefreshState.isFresh(fetchedAt: cache.fetchedAt, now: now) {
        badge = .none
      } else {
        badge = .outdated
      }
      return .data(cache.forecast, fetchedAt: cache.fetchedAt, badge: badge)
    }
    if isFetching { return .loading }
    if let failure { return .error(failure) }
    return .loading
  }
}
