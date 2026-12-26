import Foundation

/// Watches one metric and decides when it counts as overloaded. Pure: time comes from the caller.
///
/// ```
/// normal --(value >= threshold)--> pending(since)
/// pending --(value < threshold)--> normal
/// pending --(held for `sustained` and the cooldown is over)--> overloaded   [raised]
/// overloaded --(value < threshold - hysteresis)--> normal                   [cleared]
/// ```
struct OverloadDetector: Sendable {
  enum State: Hashable, Sendable {
    case normal
    case pending(since: Date)
    case overloaded
  }

  enum Event: Hashable, Sendable {
    /// Carries the value that completed the streak.
    case raised(Double)
    case cleared
  }

  private(set) var state = State.normal
  private var lastRaise: Date?
  private var lastSampleDate: Date?
  private let maxGap: TimeInterval

  init(maxGap: TimeInterval = SamplingPolicy.maxSampleGap) {
    self.maxGap = maxGap
  }

  var isOverloaded: Bool { state == .overloaded }

  /// Feeds one measurement.
  ///
  /// - `.seeding` and `.notSampled` change nothing: a counter that is merely warming up says
  ///   nothing about the load, so a pending streak survives it.
  /// - `.unavailable`, a sample gap (longer than `maxGap`, or the clock going backwards) and a
  ///   disabled rule reset the streak and clear an active alert.
  mutating func ingest(
    _ measurement: MetricReading<Double>,
    at now: Date,
    rule: AlertRule,
    hysteresis: Int,
    cooldown: TimeInterval
  ) -> Event? {
    guard rule.isEnabled else { return reset() }
    let value: Double
    switch measurement {
    case .seeding, .notSampled:
      return nil
    case .unavailable:
      return reset()
    case .value(let sampled):
      value = sampled
    }

    var event: Event?
    if let lastSampleDate {
      let elapsed = now.timeIntervalSince(lastSampleDate)
      // The same instant twice carries no new information.
      if elapsed == 0 { return nil }
      if elapsed < 0 || elapsed > maxGap { event = reset() }
    }
    lastSampleDate = now

    let threshold = Double(rule.threshold)
    switch state {
    case .normal:
      if value >= threshold { state = .pending(since: now) }
    case .pending(let since):
      if value < threshold {
        state = .normal
      } else if now.timeIntervalSince(since) >= Double(rule.sustainedSeconds),
        lastRaise.map({ now.timeIntervalSince($0) >= cooldown }) ?? true
      {
        state = .overloaded
        lastRaise = now
        return .raised(value)
      }
    case .overloaded:
      if value < threshold - Double(hysteresis) {
        state = .normal
        return .cleared
      }
    }
    return event
  }

  /// Forgets the streak and any active alert. The cooldown of the last alert is kept, so
  /// toggling a rule cannot be used to get around it.
  mutating func reset() -> Event? {
    let wasOverloaded = isOverloaded
    state = .normal
    lastSampleDate = nil
    return wasOverloaded ? .cleared : nil
  }
}
