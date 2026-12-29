#if os(macOS)
  import SwiftUI

  struct DownloadsSettingsView: View {
    @Bindable var model: DownloadsModel

    var body: some View {
      Stepper(
        L10n.format(
          "Keep a finished download in the notch for %lld s",
          model.preferences.finishedDisplaySeconds),
        value: $model.preferences.finishedDisplaySeconds,
        in: DownloadsPreferences.displaySecondsRange
      )
      switch model.access {
      case .granted:
        Label(L10n.string("Watching the Downloads folder"), systemImage: "checkmark.circle")
          .foregroundStyle(.secondary)
      case .notConnected:
        Button(L10n.string("Connect Downloads Folder"), action: model.connect)
          .disabled(model.isConnecting)
      case .denied:
        Button(L10n.string("Open Downloads Privacy Settings"), action: model.openPrivacySettings)
        Button(L10n.string("Check Again"), action: model.connect)
      case .unavailable:
        Button(L10n.string("Check Again"), action: model.connect)
      }
      Text(
        L10n.string(
          "Safari, Chrome, Brave, Arc, Edge and Firefox downloads are recognized by their partial files. Only Safari tells the total size, so other browsers show the size so far instead of a percentage. File names and sizes stay in memory."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
