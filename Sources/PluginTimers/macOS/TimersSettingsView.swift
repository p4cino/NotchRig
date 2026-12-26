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
