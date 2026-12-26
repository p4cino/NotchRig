#if os(macOS)
  import SwiftUI

  struct BluetoothBatterySettingsView: View {
    @Bindable var model: BluetoothBatteryModel

    var body: some View {
      Toggle(
        "Show a Live Activity when an accessory connects",
        isOn: $model.preferences.showsConnectActivity)
      Toggle("Warn when the battery runs low", isOn: $model.preferences.showsLowBatteryAlerts)
      Stepper(
        "Low battery threshold: \(model.preferences.lowBatteryThreshold)%",
        value: $model.preferences.lowBatteryThreshold,
        in: BluetoothBatteryPreferences.thresholdRange,
        step: 5
      )
      .onAppear(perform: model.checkAccess)
      if model.access.isActionable {
        Button(
          model.access == .denied ? "Open Bluetooth Privacy Settings" : "Connect Bluetooth",
          action: model.connect
        )
        .disabled(model.isRequestingAccess)
      }
      Text(
        "Battery levels come from accessories that report them to macOS, such as Apple's Magic "
          + "Mouse, Keyboard and Trackpad. AirPods and most headphones do not, so they show "
          + "“Battery unavailable”."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
