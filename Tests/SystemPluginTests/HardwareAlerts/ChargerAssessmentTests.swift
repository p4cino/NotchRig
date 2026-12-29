import Testing

@testable import PluginHardwareAlerts

struct HardwareAlertsChargerAssessmentTests {
  private func reading(
    connected: Bool = true,
    rated: Int? = 30,
    battery: Double? = -12,
    input: Double? = 29,
    full: Bool = false
  ) -> ChargerReading {
    ChargerReading(
      isExternalConnected: connected, ratedWatts: rated, batteryPowerWatts: battery,
      systemPowerInWatts: input, isFullyCharged: full)
  }

  @Test func drainWhileConnectedIsACandidate() {
    #expect(
      ChargerAssessment(reading())
        == .candidate(.init(ratedWatts: 30, drainWatts: 12)))
  }

  @Test func noAdapterIsReportedAsSuch() {
    #expect(ChargerAssessment(reading(connected: false)) == .noAdapter)
  }

  @Test func chargingIsFine() {
    #expect(ChargerAssessment(reading(battery: 15)) == .ok)
    #expect(ChargerAssessment(reading(battery: 0)) == .ok)
  }

  @Test(
    "The drain must reach max(5 W, 10 % of the rated power)",
    arguments: [
      // rated, drain, isCandidate
      (30, 4.9, false), (30, 5.0, true), (30, 5.1, true),
      (60, 5.9, false), (60, 6.0, true),
      (100, 9.9, false), (100, 10.0, true), (100, 40.0, true),
      (5, 5.0, true), (5, 4.0, false),
    ])
  func drainThreshold(rated: Int, drain: Double, isCandidate: Bool) {
    let assessment = ChargerAssessment(
      reading(rated: rated, battery: -drain, input: Double(rated)))
    #expect((assessment != .ok) == isCandidate)
  }

  @Test func unknownRatedPowerIsNotJudged() {
    #expect(ChargerAssessment(reading(rated: nil)) == .ok)
    #expect(ChargerAssessment(reading(rated: 0)) == .ok)
    #expect(ChargerAssessment(reading(rated: -5)) == .ok)
  }

  @Test func missingBatteryPowerIsNotJudged() {
    #expect(ChargerAssessment(reading(battery: nil)) == .ok)
  }

  @Test func aFullyChargedBatteryHoldingIsNotJudged() {
    #expect(ChargerAssessment(reading(full: true)) == .ok)
  }

  @Test func inputBelowSixtyPercentOfRatedMeansTheChargerIsNotTheLimit() {
    #expect(ChargerAssessment(reading(rated: 100, battery: -20, input: 59.9)) == .ok)
    #expect(
      ChargerAssessment(reading(rated: 100, battery: -20, input: 60))
        == .candidate(.init(ratedWatts: 100, drainWatts: 20)))
  }

  @Test func absentInputDoesNotBlockACandidate() {
    #expect(ChargerAssessment(reading(input: nil)) != .ok)
  }
}
