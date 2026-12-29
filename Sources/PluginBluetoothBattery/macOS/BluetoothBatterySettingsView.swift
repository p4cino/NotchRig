#if os(macOS)
  import SwiftUI

  struct BluetoothBatterySettingsView: View {
    @Bindable var model: BluetoothBatteryModel

    var body: some View {
      Toggle(
        L10n.string("Show a Live Activity when an accessory connects"),
        isOn: $model.preferences.showsConnectActivity)
      Toggle(
        L10n.string("Warn when the battery runs low"),
        isOn: $model.preferences.showsLowBatteryAlerts)
      Stepper(
        L10n.format("Low battery threshold: %lld%%", model.preferences.lowBatteryThreshold),
        value: $model.preferences.lowBatteryThreshold,
        in: BluetoothBatteryPreferences.thresholdRange,
        step: 5
      )
      .onAppear(perform: model.checkAccess)
      if model.access.isActionable {
        Button(
          model.access == .denied
            ? L10n.string("Open Bluetooth Privacy Settings") : L10n.string("Connect Bluetooth"),
          action: model.connect
        )
        .disabled(model.isRequestingAccess)
      }
      Text(
        L10n.string(
          "Battery levels come from accessories that report them to macOS, such as Apple's Magic "
            + "Mouse, Keyboard and Trackpad. AirPods and most headphones do not, so they show "
            + "“Battery unavailable”."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
