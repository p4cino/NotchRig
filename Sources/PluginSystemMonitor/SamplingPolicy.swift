import Foundation

/// What the sampling loop reads and how often.
struct SamplingPlan: Hashable, Sendable {
  enum Mode: Hashable, Sendable {
    /// The view is on screen: every metric once a second, feeding the sparklines.
    case foreground
    /// Only alert rules are armed: the enabled metrics every few seconds, no history.
    case background
  }

  var mode: Mode
  var interval: TimeInterval
  var metrics: Set<MonitorMetric>
}

/// Decides whether and how fast to sample. Pure, so every case is a table test.
enum SamplingPolicy {
  static let foregroundInterval: TimeInterval = 1
  /// Background sampling is fixed at 5 s: the shortest sustained window is 10 s, so this still
  /// yields two samples inside it and detects an overload within 5 s, at a negligible cost.
  static let backgroundInterval: TimeInterval = 5
  /// A gap between two samples longer than this (three background intervals) means the Mac slept
  /// or the clock jumped: deltas and streaks from before it are discarded.
  static let maxSampleGap: TimeInterval = backgroundInterval * 3

  /// `nil` when nothing needs sampling: the view is hidden and no alert rule is enabled.
  static func plan(isViewVisible: Bool, preferences: MonitorPreferences) -> SamplingPlan? {
    if isViewVisible {
      return SamplingPlan(
        mode: .foreground, interval: foregroundInterval, metrics: Set(MonitorMetric.allCases))
    }
    let armed = Set(MonitorMetric.alertable.filter { preferences.rule(for: $0).isEnabled })
    guard !armed.isEmpty else { return nil }
    return SamplingPlan(mode: .background, interval: backgroundInterval, metrics: armed)
  }
}
