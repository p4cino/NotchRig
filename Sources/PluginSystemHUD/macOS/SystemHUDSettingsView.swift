#if os(macOS)
  import SwiftUI

  struct SystemHUDSettingsView: View {
    @Bindable var model: SystemHUDModel

    var body: some View {
      Toggle("Show Volume HUD", isOn: $model.preferences.showVolumeHUD)
      Toggle("Show Brightness HUD", isOn: $model.preferences.showBrightnessHUD)
      Toggle("Show Keyboard Backlight HUD", isOn: $model.preferences.showKeyboardBacklightHUD)
      Stepper(
        "Auto-hide after: \(formattedSeconds) s",
        value: $model.preferences.autoHideSeconds,
        in: SystemHUDPreferences.autoHideRange,
        step: 0.5
      )
    }

    private var formattedSeconds: String {
      model.preferences.autoHideSeconds.formatted(.number.precision(.fractionLength(1)))
    }
  }
#endif
