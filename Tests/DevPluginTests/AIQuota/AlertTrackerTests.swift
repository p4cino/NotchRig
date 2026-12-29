import Foundation
import Testing

@testable import PluginAIQuota

private func window(
  _ percent: Int, id: String = "month", resetsAt: Date? = quotaNow.addingTimeInterval(86_400)
) -> QuotaWindow {
  QuotaWindow(id: id, label: id, usedFraction: Double(percent) / 100, resetsAt: resetsAt)
}

private let key = AlertKey(provider: .claude, window: "month")

struct AlertTrackerTests {
  @Test func belowTheThresholdRaisesNothing() {
    var tracker = AlertTracker()
    #expect(tracker.evaluate(provider: .claude, windows: [window(79)], threshold: 80).isEmpty)
    #expect(tracker.raisedKeys.isEmpty)
  }

  @Test func crossingRaisesOnceAndStaysQuiet() {
    var tracker = AlertTracker()
    #expect(tracker.evaluate(provider: .claude, windows: [window(80)], threshold: 80) == ["month"])
    for percent in [81, 90, 100, 120] {
      #expect(
        tracker.evaluate(provider: .claude, windows: [window(percent)], threshold: 80).isEmpty)
    }
    #expect(tracker.isRaised(key))
  }

  @Test func hoveringAroundTheThresholdDoesNotRaiseAgain() {
    var tracker = AlertTracker()
    tracker.evaluate(provider: .claude, windows: [window(82)], threshold: 80)
    // Inside the hysteresis band (76...79) the alert stays raised, so crossing back up is silent.
    for percent in [79, 81, 76, 80, 77, 85] {
      #expect(
        tracker.evaluate(provider: .claude, windows: [window(percent)], threshold: 80).isEmpty)
      #expect(tracker.isRaised(key))
    }
  }

  @Test func fallingBelowTheBandRearmsTheAlert() {
    var tracker = AlertTracker()
    tracker.evaluate(provider: .claude, windows: [window(85)], threshold: 80)
    #expect(tracker.evaluate(provider: .claude, windows: [window(74)], threshold: 80).isEmpty)
    #expect(!tracker.isRaised(key))
    #expect(tracker.evaluate(provider: .claude, windows: [window(80)], threshold: 80) == ["month"])
  }

  @Test func theEdgeOfTheBandStillCounts() {
    var tracker = AlertTracker()
    tracker.evaluate(provider: .claude, windows: [window(85)], threshold: 80)
    tracker.evaluate(provider: .claude, windows: [window(75)], threshold: 80)
    #expect(tracker.isRaised(key))
    tracker.evaluate(provider: .claude, windows: [window(74)], threshold: 80)
    #expect(!tracker.isRaised(key))
  }

  @Test func aNewWindowRaisesAgainEvenWithoutDropping() {
    var tracker = AlertTracker()
    let december = quotaNow.addingTimeInterval(86_400)
    let january = december.addingTimeInterval(31 * 86_400)
    tracker.evaluate(provider: .claude, windows: [window(90, resetsAt: december)], threshold: 80)
    // The next month starts and, between two polls, usage was already back above the threshold.
    #expect(
      tracker.evaluate(provider: .claude, windows: [window(88, resetsAt: january)], threshold: 80)
        == ["month"])
  }

  @Test func aNewWindowBelowTheThresholdClearsTheOldAlert() {
    var tracker = AlertTracker()
    let december = quotaNow.addingTimeInterval(86_400)
    tracker.evaluate(provider: .claude, windows: [window(90, resetsAt: december)], threshold: 80)
    tracker.evaluate(
      provider: .claude, windows: [window(2, resetsAt: december.addingTimeInterval(86_400 * 30))],
      threshold: 80)
    #expect(!tracker.isRaised(key))
  }

  @Test func resetTimesThatDriftByMinutesAreTheSameWindow() {
    var tracker = AlertTracker()
    let end = quotaNow.addingTimeInterval(3 * 3600)
    tracker.evaluate(
      provider: .codex, windows: [window(90, id: "5h", resetsAt: end)], threshold: 80)
    // A log that says "resets in N seconds" gives a slightly different end on every read.
    for drift in [3.0, -40.0, 200.0, 400.0, 590.0] {
      let window = window(91, id: "5h", resetsAt: end.addingTimeInterval(drift))
      #expect(tracker.evaluate(provider: .codex, windows: [window], threshold: 80).isEmpty)
    }
  }

  @Test func resetTimesFarApartAreDifferentWindows() {
    var tracker = AlertTracker()
    let end = quotaNow.addingTimeInterval(3 * 3600)
    tracker.evaluate(
      provider: .codex, windows: [window(90, id: "5h", resetsAt: end)], threshold: 80)
    let later = window(90, id: "5h", resetsAt: end.addingTimeInterval(5 * 3600))
    #expect(tracker.evaluate(provider: .codex, windows: [later], threshold: 80) == ["5h"])
  }

  @Test func windowsAndProvidersAreIndependent() {
    var tracker = AlertTracker()
    let windows = [window(90, id: "5h"), window(10, id: "weekly")]
    #expect(tracker.evaluate(provider: .codex, windows: windows, threshold: 80) == ["5h"])
    #expect(tracker.evaluate(provider: .claude, windows: [window(85)], threshold: 80) == ["month"])
    #expect(
      tracker.raisedKeys == [
        AlertKey(provider: .claude, window: "month"), AlertKey(provider: .codex, window: "5h"),
      ])
    tracker.forget(provider: .codex)
    #expect(tracker.raisedKeys == [key])
  }

  @Test func aWindowThatDisappearsLosesItsAlert() {
    var tracker = AlertTracker()
    tracker.evaluate(provider: .codex, windows: [window(90, id: "5h")], threshold: 80)
    tracker.evaluate(provider: .codex, windows: [], threshold: 80)
    #expect(tracker.raisedKeys.isEmpty)
  }

  @Test func changingTheThresholdIsJudgedByTheSameRules() {
    var tracker = AlertTracker()
    #expect(tracker.evaluate(provider: .claude, windows: [window(70)], threshold: 80).isEmpty)
    // Lowering it raises, once.
    #expect(tracker.evaluate(provider: .claude, windows: [window(70)], threshold: 60) == ["month"])
    #expect(tracker.evaluate(provider: .claude, windows: [window(70)], threshold: 60).isEmpty)
    // Raising it far enough clears, and the next crossing raises again.
    tracker.evaluate(provider: .claude, windows: [window(70)], threshold: 90)
    #expect(!tracker.isRaised(key))
  }

  @Test func acknowledgingHidesTheWarningUntilTheNextCrossing() {
    var tracker = AlertTracker()
    tracker.evaluate(provider: .claude, windows: [window(90)], threshold: 80)
    #expect(tracker.unacknowledgedKeys == [key])
    tracker.acknowledgeAll()
    #expect(tracker.unacknowledgedKeys.isEmpty)
    #expect(tracker.isRaised(key))
    // Still high: not raised again, so not unacknowledged again.
    tracker.evaluate(provider: .claude, windows: [window(95)], threshold: 80)
    #expect(tracker.unacknowledgedKeys.isEmpty)
    tracker.evaluate(provider: .claude, windows: [window(10)], threshold: 80)
    tracker.evaluate(provider: .claude, windows: [window(90)], threshold: 80)
    #expect(tracker.unacknowledgedKeys == [key])
  }

  @Test func windowsWithoutAResetTimeAreOnePeriod() {
    var tracker = AlertTracker()
    #expect(
      tracker.evaluate(provider: .codex, windows: [window(90, resetsAt: nil)], threshold: 80)
        == ["month"])
    #expect(
      tracker.evaluate(provider: .codex, windows: [window(92, resetsAt: nil)], threshold: 80)
        .isEmpty)
  }

  @Test func roundTripsThroughJSONIncludingTheAcknowledgement() throws {
    var tracker = AlertTracker()
    tracker.evaluate(provider: .claude, windows: [window(90)], threshold: 80)
    tracker.evaluate(provider: .codex, windows: [window(95, id: "5h")], threshold: 80)
    tracker.acknowledgeAll()
    tracker.evaluate(provider: .copilot, windows: [window(99)], threshold: 80)
    let restored = try JSONDecoder().decode(AlertTracker.self, from: JSONEncoder().encode(tracker))
    #expect(restored == tracker)
    #expect(restored.unacknowledgedKeys == [AlertKey(provider: .copilot, window: "month")])
  }

  @Test func damagedEntriesCostOnlyThemselves() throws {
    let json = """
      [{"key":{"provider":"claude","window":"month"},"state":{"isAcknowledged":false}},
       {"key":{"provider":"nobody","window":"x"},"state":{"isAcknowledged":false}},
       "garbage"]
      """
    let tracker = try JSONDecoder().decode(AlertTracker.self, from: Data(json.utf8))
    #expect(tracker.raisedKeys == [key])
    let empty = try JSONDecoder().decode(AlertTracker.self, from: Data(#"{"a":1}"#.utf8))
    #expect(empty.raisedKeys.isEmpty)
  }

  @Test(arguments: [Double.nan, .infinity, -.infinity, -1, 1e9])
  func unusualFractionsNeverBreakTheComparison(_ value: Double) {
    let window = QuotaWindow(id: "month", label: "x", usedFraction: value, resetsAt: nil)
    #expect((0...QuotaWindow.maximumFraction).contains(window.usedFraction))
    var tracker = AlertTracker()
    tracker.evaluate(provider: .claude, windows: [window], threshold: 80)
    #expect(tracker.isRaised(key) == (window.percent >= 80))
  }
}
