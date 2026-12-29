import Foundation
import Testing

@testable import PluginSystemMonitor

struct MonitorPreferencesTests {
  private func decode(_ json: String) throws -> MonitorPreferences {
    try JSONDecoder().decode(MonitorPreferences.self, from: Data(json.utf8))
  }

  @Test func defaultsArmOnlyCPUAndKeepTheOthersQuiet() {
    let preferences = MonitorPreferences()
    #expect(
      preferences.rule(for: .cpu) == AlertRule(isEnabled: true, threshold: 90, sustainedSeconds: 60)
    )
    for metric in [MonitorMetric.memory, .gpu, .disk] {
      #expect(
        preferences.rule(for: metric)
          == AlertRule(isEnabled: false, threshold: 95, sustainedSeconds: 60))
    }
    #expect(preferences.hysteresis == 5)
    #expect(preferences.cooldownSeconds == 600)
  }

  @Test func networkHasNoAlertRule() {
    var preferences = MonitorPreferences()
    #expect(!preferences.rule(for: .network).isEnabled)
    preferences.setRule(
      AlertRule(isEnabled: true, threshold: 80, sustainedSeconds: 30), for: .network)
    #expect(!preferences.rule(for: .network).isEnabled)
  }

  @Test func roundTripKeepsEveryValue() throws {
    var preferences = MonitorPreferences()
    preferences.setRule(
      AlertRule(isEnabled: true, threshold: 75, sustainedSeconds: 120), for: .memory)
    preferences.setRule(
      AlertRule(isEnabled: false, threshold: 60, sustainedSeconds: 15), for: .cpu)
    preferences.hysteresis = 12
    preferences.cooldownSeconds = 1_800
    let decoded = try JSONDecoder().decode(
      MonitorPreferences.self, from: JSONEncoder().encode(preferences))
    #expect(decoded == preferences)
  }

  @Test func ruleValuesAreClampedWhenAssigned() {
    var rule = AlertRule(isEnabled: true, threshold: 10, sustainedSeconds: 1)
    #expect(rule.threshold == 50)
    #expect(rule.sustainedSeconds == 10)
    rule.threshold = 500
    rule.sustainedSeconds = 99_999
    #expect(rule.threshold == 100)
    #expect(rule.sustainedSeconds == 600)

    var preferences = MonitorPreferences()
    preferences.hysteresis = 0
    preferences.cooldownSeconds = 1
    #expect(preferences.hysteresis == 1)
    #expect(preferences.cooldownSeconds == 60)
    preferences.hysteresis = 99
    preferences.cooldownSeconds = 1_000_000
    #expect(preferences.hysteresis == 30)
    #expect(preferences.cooldownSeconds == 7_200)
  }

  @Test func decodingClampsOutOfRangeValues() throws {
    let preferences = try decode(
      """
      {"rules": {"cpu": {"isEnabled": true, "threshold": 3, "sustainedSeconds": 99999}},
       "hysteresis": 500, "cooldownSeconds": -4}
      """)
    #expect(preferences.rule(for: .cpu).threshold == 50)
    #expect(preferences.rule(for: .cpu).sustainedSeconds == 600)
    #expect(preferences.hysteresis == 30)
    #expect(preferences.cooldownSeconds == 60)
  }

  @Test func decodingFallsBackPerFieldAndIgnoresUnknownMetrics() throws {
    let preferences = try decode(
      """
      {"rules": {"memory": {"isEnabled": "yes", "threshold": 80},
                 "gpu": 7,
                 "network": {"isEnabled": true, "threshold": 60, "sustainedSeconds": 20},
                 "toaster": {"isEnabled": true}},
       "hysteresis": "lots"}
      """)
    // Malformed fields fall back to the metric's default, valid ones are kept.
    #expect(
      preferences.rule(for: .memory)
        == AlertRule(isEnabled: false, threshold: 80, sustainedSeconds: 60))
    #expect(preferences.rule(for: .gpu) == AlertRule.standard(for: .gpu))
    #expect(!preferences.rule(for: .network).isEnabled)
    #expect(preferences.hysteresis == 5)
  }

  @Test(arguments: ["{}", "[]", "null", #"{"rules": 3}"#, #"{"rules": []}"#])
  func corruptJSONFallsBackToDefaults(json: String) throws {
    let decoded = try? decode(json)
    #expect(decoded == nil || decoded == MonitorPreferences())
  }
}

struct MetricFormattingTests {
  @Test(arguments: [
    (0.0, "0 B"),
    (999.0, "999 B"),
    (1_000.0, "1.0 KB"),
    (1_500.0, "1.5 KB"),
    (12_345.0, "12 KB"),
    (999_999.0, "1.0 MB"),
    (25_448_448_000.0, "25 GB"),
    (3_400_000.0, "3.4 MB"),
    (1_200_000_000_000.0, "1.2 TB"),
    (-5.0, "0 B"),
  ])
  func formatsBytes(count: Double, expected: String) {
    #expect(MetricFormatting.bytes(count) == expected)
  }

  @Test func formatsRatesAndPercentages() {
    #expect(MetricFormatting.bytesPerSecond(2_500) == "2.5 KB/s")
    #expect(MetricFormatting.percent(49.6) == "50%")
    #expect(MetricFormatting.percent(140) == "100%")
    #expect(MetricFormatting.percent(-1) == "0%")
  }

  @Test(arguments: [
    (10, "10 s"),
    (60, "1 min"),
    (90, "1 min 30 s"),
    (600, "10 min"),
    (3_600, "1 h"),
    (5_400, "1 h 30 min"),
  ])
  func formatsDurations(seconds: Int, expected: String) {
    #expect(MetricFormatting.duration(seconds: seconds) == expected)
  }
}
