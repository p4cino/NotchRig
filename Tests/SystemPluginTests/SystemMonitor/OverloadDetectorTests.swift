import Foundation
import Testing

@testable import PluginSystemMonitor

struct OverloadDetectorTests {
  private let start = Date(timeIntervalSinceReferenceDate: 0)
  private let rule = AlertRule(isEnabled: true, threshold: 90, sustainedSeconds: 30)
  private var detector = OverloadDetector(maxGap: 15)

  private func at(_ seconds: TimeInterval) -> Date { start + seconds }

  private mutating func feed(
    _ measurement: MetricReading<Double>, at seconds: TimeInterval, rule: AlertRule? = nil,
    hysteresis: Int = 5, cooldown: TimeInterval = 600
  ) -> OverloadDetector.Event? {
    detector.ingest(
      measurement, at: at(seconds), rule: rule ?? self.rule, hysteresis: hysteresis,
      cooldown: cooldown)
  }

  /// Feeds `value` every `step` seconds from `from` to `through` and returns the first event.
  private mutating func feed(
    _ value: Double, from: TimeInterval, through: TimeInterval, step: TimeInterval = 5,
    cooldown: TimeInterval = 600
  ) -> (event: OverloadDetector.Event, at: TimeInterval)? {
    for time in stride(from: from, through: through, by: step) {
      if let event = feed(.value(value), at: time, cooldown: cooldown) {
        return (event, time)
      }
    }
    return nil
  }

  // MARK: Sustained

  @Test mutating func raisesExactlyWhenTheStreakReachesTheSustainedDuration() {
    #expect(feed(.value(95), at: 0) == nil)
    #expect(detector.state == .pending(since: at(0)))
    #expect(feed(.value(95), at: 10) == nil)
    #expect(feed(.value(95), at: 20) == nil)
    #expect(feed(.value(95), at: 29.9) == nil)
    #expect(feed(.value(96), at: 30) == .raised(96))
    #expect(detector.isOverloaded)
  }

  @Test mutating func aValueEqualToTheThresholdCounts() {
    #expect(feed(90, from: 0, through: 25) == nil)
    #expect(feed(.value(90), at: 30) == .raised(90))
  }

  @Test mutating func aDipBelowTheThresholdBreaksTheStreak() {
    #expect(feed(95, from: 0, through: 20) == nil)
    #expect(feed(.value(89.9), at: 25) == nil)
    #expect(detector.state == .normal)
    // The streak starts over: 30 s from the new start, not from the old one.
    #expect(feed(95, from: 26, through: 55, step: 10) == nil)
    #expect(feed(.value(95), at: 56) == .raised(95))
  }

  @Test mutating func aShortSpikeNeverRaises() {
    #expect(feed(95, from: 0, through: 25) == nil)
    #expect(feed(.value(10), at: 30) == nil)
    #expect(detector.state == .normal)
  }

  // MARK: Hysteresis

  @Test mutating func clearsOnlyBelowThresholdMinusHysteresis() {
    _ = feed(95, from: 0, through: 30)
    #expect(detector.isOverloaded)
    // Hovering inside the band: neither flapping nor clearing.
    #expect(feed(.value(88), at: 35) == nil)
    #expect(feed(.value(85), at: 40) == nil)
    #expect(feed(.value(92), at: 45) == nil)
    #expect(detector.isOverloaded)
    #expect(feed(.value(84.9), at: 50) == .cleared)
    #expect(detector.state == .normal)
  }

  @Test mutating func hysteresisIsConfigurable() {
    _ = feed(95, from: 0, through: 30)
    #expect(feed(.value(80), at: 35, hysteresis: 10) == nil)
    #expect(feed(.value(79), at: 40, hysteresis: 10) == .cleared)
  }

  // MARK: Cooldown

  @Test mutating func aSecondAlertWaitsForTheCooldown() {
    #expect(feed(95, from: 0, through: 30)?.event == .raised(95))
    #expect(feed(.value(10), at: 35) == .cleared)

    // High again straight away: the streak is long enough but the cooldown (600 s) is not over.
    #expect(feed(95, from: 40, through: 625) == nil)
    #expect(detector.state == .pending(since: at(40)))

    // The first sample after the cooldown raises it.
    #expect(feed(.value(95), at: 629) == nil)
    #expect(feed(.value(95), at: 630) == .raised(95))
  }

  @Test mutating func theCooldownDoesNotDelayTheFirstAlert() {
    #expect(feed(95, from: 0, through: 30, cooldown: 7_200)?.at == 30)
  }

  // MARK: Unknown values

  @Test mutating func anUnavailableMetricResetsAPendingStreak() {
    #expect(feed(95, from: 0, through: 20) == nil)
    #expect(feed(.unavailable, at: 25) == nil)
    #expect(detector.state == .normal)
    #expect(feed(95, from: 26, through: 55, step: 10) == nil)
    #expect(feed(.value(95), at: 56) == .raised(95))
  }

  @Test mutating func anUnavailableMetricClearsAnActiveAlert() {
    _ = feed(95, from: 0, through: 30)
    #expect(feed(.unavailable, at: 35) == .cleared)
    #expect(!detector.isOverloaded)
  }

  @Test mutating func seedingLeavesThePendingStreakAlone() {
    #expect(feed(95, from: 0, through: 20) == nil)
    #expect(feed(.seeding, at: 25) == nil)
    #expect(feed(.notSampled, at: 26) == nil)
    #expect(detector.state == .pending(since: at(0)))
    #expect(feed(.value(95), at: 30) == .raised(95))
  }

  @Test mutating func seedingLeavesAnActiveAlertAlone() {
    _ = feed(95, from: 0, through: 30)
    #expect(feed(.seeding, at: 35) == nil)
    #expect(detector.isOverloaded)
  }

  // MARK: Gaps

  @Test mutating func aSampleGapDropsAStreakFromBeforeTheSleep() {
    _ = feed(.value(95), at: 0)
    _ = feed(.value(95), at: 10)
    // The Mac slept: the next sample is far beyond the allowed gap and starts a new streak.
    #expect(feed(.value(95), at: 500) == nil)
    #expect(detector.state == .pending(since: at(500)))
    #expect(feed(95, from: 505, through: 525) == nil)
    #expect(feed(.value(95), at: 530) == .raised(95))
  }

  @Test mutating func aSampleGapClearsAnActiveAlertAndJudgesTheNewValueFresh() {
    _ = feed(95, from: 0, through: 30)
    #expect(feed(.value(95), at: 500) == .cleared)
    #expect(detector.state == .pending(since: at(500)))
  }

  @Test mutating func theClockGoingBackwardsResets() {
    _ = feed(.value(95), at: 100)
    _ = feed(.value(95), at: 110)
    #expect(feed(.value(95), at: 50) == nil)
    #expect(detector.state == .pending(since: at(50)))
  }

  @Test mutating func theSameInstantTwiceIsIgnored() {
    _ = feed(.value(95), at: 0)
    #expect(feed(.value(10), at: 0) == nil)
    #expect(detector.state == .pending(since: at(0)))
  }

  // MARK: Rules

  @Test mutating func aDisabledRuleResetsAndNeverRaises() {
    var disabled = rule
    disabled.isEnabled = false
    #expect(feed(.value(99), at: 0, rule: disabled) == nil)
    #expect(detector.state == .normal)

    _ = feed(95, from: 10, through: 40)
    #expect(detector.isOverloaded)
    #expect(feed(.value(99), at: 45, rule: disabled) == .cleared)
  }

  @Test mutating func resetClearsAnActiveAlertOnce() {
    _ = feed(95, from: 0, through: 30)
    #expect(detector.reset() == .cleared)
    #expect(detector.reset() == nil)
  }

  @Test mutating func resetKeepsTheCooldownOfTheLastAlert() {
    _ = feed(95, from: 0, through: 30)
    _ = detector.reset()
    #expect(feed(95, from: 40, through: 300) == nil)
  }

  @Test mutating func aChangedRuleAppliesToTheRunningStreak() {
    _ = feed(.value(95), at: 0)
    _ = feed(.value(95), at: 5)
    var relaxed = rule
    relaxed.sustainedSeconds = 10
    #expect(feed(.value(95), at: 10, rule: relaxed) == .raised(95))
  }
}
