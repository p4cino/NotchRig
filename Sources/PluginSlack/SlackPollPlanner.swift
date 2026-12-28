import Foundation

/// When to poll and when to alert. Pure, so every rule is tested without a clock or a network.
enum SlackPollPlanner {
  /// While the tab is on screen.
  static let visibleInterval: TimeInterval = 30
  /// While only mention alerts want fresh data.
  static let alertInterval: TimeInterval = 120
  /// Opening the tab again soon after a poll does not poll again at once.
  static let minimumSpacing: TimeInterval = 10

  /// Seconds between polls, or `nil` for no polling at all.
  ///
  /// Nothing polls without a saved token, nothing polls after a problem only the user can fix,
  /// and an idle plugin (tab closed, alerts off) does not poll either.
  static func interval(
    hasToken: Bool, isHalted: Bool, isTabVisible: Bool, alertsEnabled: Bool
  ) -> TimeInterval? {
    guard hasToken, !isHalted else { return nil }
    if isTabVisible { return visibleInterval }
    return alertsEnabled ? alertInterval : nil
  }

  /// How long a freshly started loop waits before its first poll. A loop that restarts because
  /// the tab opened or closed must not turn that into a burst of requests.
  static func initialDelay(lastPoll: Date?, now: Date, interval: TimeInterval) -> TimeInterval {
    guard let lastPoll else { return 0 }
    let spacing = interval > visibleInterval ? interval : minimumSpacing
    // A clock that was set back since the last poll must not stretch the wait beyond the spacing.
    return min(max(0, lastPoll.addingTimeInterval(spacing).timeIntervalSince(now)), spacing)
  }

  // MARK: Back-off

  enum Outcome: Sendable {
    case success
    /// `consecutiveFailures` counts this one.
    case failure(SlackError, consecutiveFailures: Int)
  }

  static let maximumBackoff: TimeInterval = 15 * 60
  /// A longer pause than this is asked again after it.
  static let maximumRateLimitWait: TimeInterval = 3_600

  /// Seconds to wait, or `nil` to stop until the user acts.
  static func delay(after outcome: Outcome, interval: TimeInterval, now: Date) -> TimeInterval? {
    switch outcome {
    case .success:
      return interval
    case .failure(let error, let failures):
      if error.needsUserAction { return nil }
      if case .rateLimited(let until) = error {
        guard let until else { return max(interval, SlackWebAPI.defaultRetryAfter) }
        return max(interval, min(until.timeIntervalSince(now) + 1, maximumRateLimitWait))
      }
      let exponent = Double(min(max(failures - 1, 0), 10))
      return max(interval, min(interval * pow(2, exponent), maximumBackoff))
    }
  }

  // MARK: Alerts

  /// The newest timestamp that was already announced, and how many mentions are unread.
  struct Alert: Equatable, Sendable {
    let unreadCount: Int
    let newest: Double
  }

  /// An alert is due when alerts are on, the tab is not being looked at and a mention newer than
  /// the last announced one is unread. Announcing the same mention twice never happens, so an
  /// alert that ended by itself does not come back with the next poll.
  static func alert(
    unreadTimestamps: [Double], announcedUpTo: Double, alertsEnabled: Bool, isTabVisible: Bool
  ) -> Alert? {
    guard alertsEnabled, !isTabVisible, let newest = unreadTimestamps.max(),
      newest > announcedUpTo
    else { return nil }
    return Alert(unreadCount: unreadTimestamps.count, newest: newest)
  }
}
