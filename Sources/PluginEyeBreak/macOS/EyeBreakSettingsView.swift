#if os(macOS)
  import SwiftUI

  struct EyeBreakSettingsView: View {
    @Bindable var model: EyeBreakModel

    var body: some View {
      Stepper(
        value: $model.configuration.workIntervalMinutes,
        in: EyeBreakConfiguration.workIntervalRange
      ) {
        Text("Remind every \(model.configuration.workIntervalMinutes) min")
      }
      Stepper(
        value: $model.configuration.breakDurationSeconds,
        in: EyeBreakConfiguration.breakDurationRange,
        step: 5
      ) {
        Text("Break length: \(model.configuration.breakDurationSeconds) s")
      }
      Stepper(
        value: $model.configuration.snoozeMinutes,
        in: EyeBreakConfiguration.snoozeMinutesRange
      ) {
        Text("Snooze for \(model.configuration.snoozeMinutes) min")
      }
      Text(
        "Screen Time is kept in memory only, resets at midnight, and pauses on lock or sleep. Call detection reads only whether the default input device is running — no microphone access or audio recording is used."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
