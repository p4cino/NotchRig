#if os(macOS)
  import SwiftUI

  struct HardwareAlertsSettingsView: View {
    @Bindable var model: HardwareAlertsModel

    var body: some View {
      Toggle("Warn when the load exceeds the charger", isOn: $model.preferences.checksCharger)
      Toggle("Warn about slower USB links than before", isOn: $model.preferences.checksUSB)
      Stepper(
        "Alert again after \(cooldownMinutes) min",
        value: cooldownBinding,
        in: 1...1_440,
        step: 5
      )
    }

    private var cooldownMinutes: Int {
      Int((model.preferences.cooldown / 60).rounded())
    }

    private var cooldownBinding: Binding<Int> {
      Binding(
        get: { cooldownMinutes },
        set: { model.preferences.cooldown = TimeInterval($0 * 60) }
      )
    }
  }
#endif
