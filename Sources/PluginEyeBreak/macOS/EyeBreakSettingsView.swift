#if os(macOS)
  import SwiftUI

  struct EyeBreakSettingsView: View {
    @Bindable var model: EyeBreakModel

    var body: some View {
      Stepper(
        value: $model.configuration.workIntervalMinutes,
        in: EyeBreakConfiguration.workIntervalRange
      ) {
        Text(L10n.format("Remind every %lld min", model.configuration.workIntervalMinutes))
      }
      Stepper(
        value: $model.configuration.breakDurationSeconds,
        in: EyeBreakConfiguration.breakDurationRange,
        step: 5
      ) {
        Text(L10n.format("Break length: %lld s", model.configuration.breakDurationSeconds))
      }
      Stepper(
        value: $model.configuration.snoozeMinutes,
        in: EyeBreakConfiguration.snoozeMinutesRange
      ) {
        Text(L10n.format("Snooze for %lld min", model.configuration.snoozeMinutes))
      }
      Text(
        L10n.string(
          "Screen Time is kept in memory only, resets at midnight, and pauses on lock or sleep. Call detection reads only whether the default input device is running — no microphone access or audio recording is used."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
