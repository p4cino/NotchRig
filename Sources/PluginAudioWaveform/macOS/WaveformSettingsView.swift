#if os(macOS)
  import SwiftUI

  struct WaveformSettingsView: View {
    let model: WaveformModel

    var body: some View {
      LabeledContent(L10n.string("Status"), value: statusText)
      if model.isConnected {
        Button(L10n.string("Disconnect"), action: model.disconnect)
      } else {
        Button(L10n.string("Connect"), action: model.connect)
          .disabled(model.phase == .connecting)
      }
      Picker(
        L10n.string("Compact Visualizer"),
        selection: Binding(
          get: { model.compactVisualizerMode },
          set: { model.setCompactVisualizerMode($0) }
        )
      ) {
        Text(L10n.string("Off")).tag(CompactVisualizerMode.off)
        Text(L10n.string("Decorative")).tag(CompactVisualizerMode.decorative)
        Text(L10n.string("Live levels")).tag(CompactVisualizerMode.live)
      }
      Text(compactVisualizerDescription)
        .font(.caption)
        .foregroundStyle(.secondary)
      Button(L10n.string("Open Privacy Settings…"), action: model.openPrivacySettings)
    }

    private var statusText: String {
      switch model.phase {
      case .notConnected: L10n.string("Not connected")
      case .connecting: L10n.string("Waiting for your answer")
      case .hidden, .paused: L10n.string("Connected, idle")
      case .capturing: L10n.string("Listening")
      case .failed: L10n.string("Could not start")
      }
    }

    private var compactVisualizerDescription: String {
      switch model.compactVisualizerMode {
      case .off:
        L10n.string(
          "Compact visualizer is off. No background audio capture or animation runs while collapsed."
        )
      case .decorative:
        L10n.string(
          "Decorative visualizer (not real audio levels). Animates from playback state only with near-zero CPU."
        )
      case .live:
        if model.isConnected {
          L10n.string(
            "Battery note: keeping live levels active while playback continues with the notch collapsed keeps the system audio tap running for the whole track. Silence shows flat bars."
          )
        } else {
          L10n.string(
            "Press Connect first to allow System Audio Recording. Battery note: live levels keep the system audio tap running during playback. Silence shows flat bars."
          )
        }
      }
    }
  }
#endif
