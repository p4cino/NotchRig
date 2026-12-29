import Testing

@testable import PluginSystemMonitor

struct SamplingPolicyTests {
  private func preferences(enabled: Set<MonitorMetric>) -> MonitorPreferences {
    var preferences = MonitorPreferences()
    for metric in MonitorMetric.alertable {
      var rule = preferences.rule(for: metric)
      rule.isEnabled = enabled.contains(metric)
      preferences.setRule(rule, for: metric)
    }
    return preferences
  }

  @Test func hiddenViewWithoutRulesNeedsNoSampling() {
    #expect(SamplingPolicy.plan(isViewVisible: false, preferences: preferences(enabled: [])) == nil)
  }

  @Test func hiddenViewSamplesOnlyEnabledRulesEveryFiveSeconds() {
    let plan = SamplingPolicy.plan(
      isViewVisible: false, preferences: preferences(enabled: [.cpu, .disk]))
    #expect(plan == SamplingPlan(mode: .background, interval: 5, metrics: [.cpu, .disk]))
  }

  @Test func visibleViewSamplesEverythingEverySecond() {
    let plan = SamplingPolicy.plan(
      isViewVisible: true, preferences: preferences(enabled: [.cpu]))
    #expect(
      plan == SamplingPlan(mode: .foreground, interval: 1, metrics: Set(MonitorMetric.allCases)))
  }

  @Test func visibleViewSamplesEvenWithoutRules() {
    #expect(
      SamplingPolicy.plan(isViewVisible: true, preferences: preferences(enabled: []))?.mode
        == .foreground)
  }

  @Test func defaultPreferencesArmOnlyTheCPURule() {
    let plan = SamplingPolicy.plan(isViewVisible: false, preferences: MonitorPreferences())
    #expect(plan?.metrics == [.cpu])
    #expect(plan?.interval == 5)
  }

  @Test func theGapGuardIsThreeBackgroundIntervals() {
    #expect(SamplingPolicy.maxSampleGap == 15)
  }
}
