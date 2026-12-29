#if os(macOS)
  import SwiftUI

  struct PerAppAudioSettingsView: View {
    let model: PerAppAudioModel

    var body: some View {
      LabeledContent(L10n.string("Status"), value: statusText)
      LabeledContent(L10n.string("Active Taps"), value: "\(model.activeTapCount)")
      if model.isConnected {
        Button(L10n.string("Disconnect"), action: model.disconnect)
        if !model.preferences.appPreferences.isEmpty {
          Button(L10n.string("Reset All App Volumes"), action: model.resetAll)
        }
      } else {
        Button(L10n.string("Connect"), action: model.connect)
          .disabled(model.phase == .connecting)
      }
      Button(L10n.string("Open Privacy Settings…"), action: model.openPrivacySettings)
    }

    private var statusText: String {
      switch model.phase {
      case .notConnected: L10n.string("Not connected")
      case .connecting: L10n.string("Waiting for your answer")
      case .connected:
        model.isOutputUnsupported
          ? L10n.string("Paused on duplex/virtual output") : L10n.string("Connected")
      }
    }
  }
#endif
