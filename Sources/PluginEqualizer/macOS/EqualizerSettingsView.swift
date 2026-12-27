#if os(macOS)
  import SwiftUI

  struct EqualizerSettingsView: View {
    let model: EqualizerModel

    var body: some View {
      LabeledContent("Status", value: statusText)
      Toggle(
        "Automatically bypass during calls",
        isOn: Binding(
          get: { model.preferences.autoBypassCalls },
          set: { model.setAutoBypassCalls($0) }
        )
      )
      if model.isConnected {
        Button("Disconnect", action: model.disconnect)
      } else {
        Button("Connect", action: model.connect)
          .disabled(model.phase == .connecting)
      }
      if !model.knownSources.isEmpty {
        Section("Per-Player Presets") {
          ForEach(model.knownSources) { source in
            Picker(
              source.name,
              selection: Binding(
                get: { model.playerBinding(for: source.id.rawValue) },
                set: { model.setPlayerBinding(sourceID: source.id.rawValue, preset: $0) }
              )
            ) {
              Text("Default").tag(Optional<EqualizerPreset>.none)
              ForEach(EqualizerPreset.allCases) { preset in
                Text(preset.displayName).tag(Optional(preset))
              }
            }
          }
        }
      }
      Button("Open Privacy Settings…", action: model.openPrivacySettings)
    }

    private var statusText: String {
      switch model.phase {
      case .notConnected: "Not connected"
      case .connecting: "Waiting for your answer"
      case .disabled: "Off"
      case .bypassedForCall: "Bypassed (active call)"
      case .active: "Active (\(model.activePreset.displayName))"
      case .failed(let error): error.message
      }
    }
  }
#endif
