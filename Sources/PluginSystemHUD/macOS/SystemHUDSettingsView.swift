#if os(macOS)
  import SwiftUI

  struct SystemHUDSettingsView: View {
    @Bindable var model: SystemHUDModel

    var body: some View {
      Toggle(L10n.string("Show Volume HUD"), isOn: $model.preferences.showVolumeHUD)
      Toggle(L10n.string("Show Brightness HUD"), isOn: $model.preferences.showBrightnessHUD)
      Toggle(
        L10n.string("Show Keyboard Backlight HUD"),
        isOn: $model.preferences.showKeyboardBacklightHUD)
      Stepper(
        L10n.format("Auto-hide after: %@ s", formattedSeconds),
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
