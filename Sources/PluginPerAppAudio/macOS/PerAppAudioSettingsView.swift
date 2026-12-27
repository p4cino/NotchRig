#if os(macOS)
  import SwiftUI

  struct PerAppAudioSettingsView: View {
    let model: PerAppAudioModel

    var body: some View {
      LabeledContent("Status", value: statusText)
      LabeledContent("Active Taps", value: "\(model.activeTapCount)")
      if model.isConnected {
        Button("Disconnect", action: model.disconnect)
        if !model.preferences.appPreferences.isEmpty {
          Button("Reset All App Volumes", action: model.resetAll)
        }
      } else {
        Button("Connect", action: model.connect)
          .disabled(model.phase == .connecting)
      }
      Button("Open Privacy Settings…", action: model.openPrivacySettings)
    }

    private var statusText: String {
      switch model.phase {
      case .notConnected: "Not connected"
      case .connecting: "Waiting for your answer"
      case .connected:
        model.isOutputUnsupported ? "Paused on duplex/virtual output" : "Connected"
      }
    }
  }
#endif
