#if os(macOS)
  import SwiftUI

  /// Overload alert rules: one toggle per metric with its threshold and how long it must last,
  /// plus the hysteresis and cooldown every rule shares.
  struct SystemMonitorSettingsView: View {
    @Bindable var model: SystemMonitorModel

    var body: some View {
      ForEach(MonitorMetric.alertable, id: \.self) { metric in
        let rule = binding(for: metric)
        Toggle("Alert when \(metric.title) is overloaded", isOn: rule.isEnabled)
        if rule.wrappedValue.isEnabled {
          Stepper(
            "Threshold: \(rule.wrappedValue.threshold)%",
            value: rule.threshold,
            in: AlertRule.thresholdRange,
            step: 5
          )
          Stepper(
            "Sustained for: \(MetricFormatting.duration(seconds: rule.wrappedValue.sustainedSeconds))",
            value: rule.sustainedSeconds,
            in: AlertRule.sustainedRange,
            step: 10
          )
        }
      }
      Stepper(
        "Clear \(model.preferences.hysteresis) points below the threshold",
        value: $model.preferences.hysteresis,
        in: MonitorPreferences.hysteresisRange
      )
      Stepper(
        "Alert again after: \(MetricFormatting.duration(seconds: model.preferences.cooldownSeconds))",
        value: $model.preferences.cooldownSeconds,
        in: MonitorPreferences.cooldownRange,
        step: 60
      )
      Toggle(
        "Alert on serious or critical thermal pressure",
        isOn: $model.preferences.thermalAlertEnabled
      )
      Text(
        "Event-driven macOS thermal state only (0% idle polling; does not read °C or fan RPM)."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }

    private func binding(for metric: MonitorMetric) -> Binding<AlertRule> {
      Binding(
        get: { model.preferences.rule(for: metric) },
        set: { model.preferences.setRule($0, for: metric) }
      )
    }
  }
#endif
