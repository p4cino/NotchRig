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
      Picker(
        "Compact Visualizer",
        selection: Binding(
          get: { model.compactVisualizerMode },
          set: { model.setCompactVisualizerMode($0) }
        )
      ) {
        Text("Off").tag(CompactVisualizerMode.off)
        Text("Decorative").tag(CompactVisualizerMode.decorative)
        Text("Live levels").tag(CompactVisualizerMode.live)
      }
      Text(compactVisualizerDescription)
        .font(.caption)
        .foregroundStyle(.secondary)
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

    private var compactVisualizerDescription: String {
      switch model.compactVisualizerMode {
      case .off:
        "Compact visualizer is off. No background audio capture or animation runs while collapsed."
      case .decorative:
        "Decorative visualizer (not real audio levels). Animates from playback state only with near-zero CPU."
      case .live:
        if model.isConnected {
          "Battery note: keeping live levels active while playback continues with the notch collapsed keeps the system audio tap running for the whole track. Silence shows flat bars."
        } else {
          "Press Connect first to allow System Audio Recording. Battery note: live levels keep the system audio tap running during playback. Silence shows flat bars."
        }
      }
    }
  }
#endif
