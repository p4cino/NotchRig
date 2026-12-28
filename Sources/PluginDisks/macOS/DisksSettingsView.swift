#if os(macOS)
  import SwiftUI

  struct DisksSettingsView: View {
    @Bindable var model: DisksModel

    var body: some View {
      Toggle(
        "Show a Live Activity when a drive connects", isOn: $model.preferences.showsConnectActivity)
      Toggle("List network shares", isOn: $model.preferences.includesNetworkVolumes)
      Toggle("List mounted disk images", isOn: $model.preferences.includesDiskImages)
      Text(
        "Notch Hub reads only the name, format and free space of a volume, never its contents. "
          + "Eject never forces: a volume that is in use stays mounted and macOS says why."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
