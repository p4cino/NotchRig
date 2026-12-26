#if os(macOS)
  import SwiftUI

  struct BatterySettingsView: View {
    @Bindable var model: BatteryModel

    var body: some View {
      Picker("Show Live Activity", selection: $model.preferences.visibility) {
        ForEach(BatteryPreferences.ActivityVisibility.allCases) { option in
          Text(option.title).tag(option)
        }
      }
      Stepper(
        "Low battery alert: \(model.preferences.lowBatteryThreshold)%",
        value: $model.preferences.lowBatteryThreshold,
        in: BatteryPreferences.thresholdRange,
        step: 5
      )
    }
  }
#endif
