#if os(macOS)
  import SwiftUI

  /// Overload alert rules: one toggle per metric with its threshold and how long it must last,
  /// plus the hysteresis and cooldown every rule shares.
  struct SystemMonitorSettingsView: View {
    @Bindable var model: SystemMonitorModel

    var body: some View {
      ForEach(MonitorMetric.alertable, id: \.self) { metric in
        let rule = binding(for: metric)
        Toggle(L10n.format("Alert when %@ is overloaded", metric.title), isOn: rule.isEnabled)
        if rule.wrappedValue.isEnabled {
          Stepper(
            L10n.format("Threshold: %lld%%", rule.wrappedValue.threshold),
            value: rule.threshold,
            in: AlertRule.thresholdRange,
            step: 5
          )
          Stepper(
            L10n.format(
              "Sustained for: %@",
              MetricFormatting.duration(seconds: rule.wrappedValue.sustainedSeconds)),
            value: rule.sustainedSeconds,
            in: AlertRule.sustainedRange,
            step: 10
          )
        }
      }
      Stepper(
        L10n.format("Clear %lld points below the threshold", model.preferences.hysteresis),
        value: $model.preferences.hysteresis,
        in: MonitorPreferences.hysteresisRange
      )
      Stepper(
        L10n.format(
          "Alert again after: %@",
          MetricFormatting.duration(seconds: model.preferences.cooldownSeconds)),
        value: $model.preferences.cooldownSeconds,
        in: MonitorPreferences.cooldownRange,
        step: 60
      )
      Toggle(
        L10n.string("Alert on serious or critical thermal pressure"),
        isOn: $model.preferences.thermalAlertEnabled
      )
      Text(
        L10n.string(
          "Event-driven macOS thermal state only (0% idle polling; does not read °C or fan RPM)."
        )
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
