#if os(macOS)
  import SwiftUI

  struct WaveformSettingsView: View {
    let model: WaveformModel

    var body: some View {
      LabeledContent("Status", value: statusText)
      if model.isConnected {
        Button("Disconnect", action: model.disconnect)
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
      case .hidden, .paused: "Connected, idle"
      case .capturing: "Listening"
      case .failed: "Could not start"
      }
    }
  }
#endif
