#if os(macOS)
  import SwiftUI

  struct TimersSettingsView: View {
    @Bindable var model: TimersModel

    var body: some View {
      minutesStepper("Focus", $model.configuration.focusMinutes)
      minutesStepper("Short break", $model.configuration.shortBreakMinutes)
      minutesStepper("Long break", $model.configuration.longBreakMinutes)
      Stepper(
        "Rounds before long break: \(model.configuration.roundsBeforeLongBreak)",
        value: $model.configuration.roundsBeforeLongBreak,
        in: TimersConfiguration.roundsRange
      )
      Toggle("Play sound on completion", isOn: $model.configuration.playSoundOnCompletion)
      Toggle(
        "Send notification on completion",
        isOn: Binding(
          get: { model.configuration.notifyOnCompletion },
          set: { model.setNotifyOnCompletion($0) }
        )
      )
      .disabled(model.isRequestingNotificationPermission)
      if let message = model.notificationStatusMessage {
        Text(message)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }

    private func minutesStepper(_ title: String, _ minutes: Binding<Int>) -> some View {
      Stepper(
        "\(title): \(minutes.wrappedValue) min",
        value: minutes,
        in: TimersConfiguration.minutesRange
      )
    }
  }
#endif
