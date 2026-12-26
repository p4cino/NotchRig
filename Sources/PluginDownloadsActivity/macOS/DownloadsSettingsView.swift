#if os(macOS)
  import SwiftUI

  struct DownloadsSettingsView: View {
    @Bindable var model: DownloadsModel

    var body: some View {
      Stepper(
        "Keep a finished download in the notch for \(model.preferences.finishedDisplaySeconds) s",
        value: $model.preferences.finishedDisplaySeconds,
        in: DownloadsPreferences.displaySecondsRange
      )
      switch model.access {
      case .granted:
        Label("Watching the Downloads folder", systemImage: "checkmark.circle")
          .foregroundStyle(.secondary)
      case .notConnected:
        Button("Connect Downloads Folder", action: model.connect)
          .disabled(model.isConnecting)
      case .denied:
        Button("Open Downloads Privacy Settings", action: model.openPrivacySettings)
        Button("Check Again", action: model.connect)
      case .unavailable:
        Button("Check Again", action: model.connect)
      }
      Text(
        "Safari, Chrome, Brave, Arc, Edge and Firefox downloads are recognized by their partial "
          + "files. Only Safari tells the total size, so other browsers show the size so far "
          + "instead of a percentage. File names and sizes stay in memory."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
