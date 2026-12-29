#if os(macOS)
  import SwiftUI

  struct TimersSettingsView: View {
    @Bindable var model: TimersModel

    var body: some View {
      minutesStepper(L10n.string("Focus"), $model.configuration.focusMinutes)
      minutesStepper(L10n.string("Short break"), $model.configuration.shortBreakMinutes)
      minutesStepper(L10n.string("Long break"), $model.configuration.longBreakMinutes)
      Stepper(
        L10n.format("Rounds before long break: %lld", model.configuration.roundsBeforeLongBreak),
        value: $model.configuration.roundsBeforeLongBreak,
        in: TimersConfiguration.roundsRange
      )
      Toggle(
        L10n.string("Play sound on completion"), isOn: $model.configuration.playSoundOnCompletion)
      Toggle(
        L10n.string("Send notification on completion"),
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
        L10n.format("%1$@: %2$lld min", title, minutes.wrappedValue),
        value: minutes,
        in: TimersConfiguration.minutesRange
      )
    }
  }
#endif
