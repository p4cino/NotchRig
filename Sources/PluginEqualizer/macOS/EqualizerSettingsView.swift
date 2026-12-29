#if os(macOS)
  import SwiftUI

  struct EqualizerSettingsView: View {
    let model: EqualizerModel

    var body: some View {
      LabeledContent(L10n.string("Status"), value: statusText)
      Toggle(
        L10n.string("Automatically bypass during calls"),
        isOn: Binding(
          get: { model.preferences.autoBypassCalls },
          set: { model.setAutoBypassCalls($0) }
        )
      )
      if model.isConnected {
        Button(L10n.string("Disconnect"), action: model.disconnect)
      } else {
        Button(L10n.string("Connect"), action: model.connect)
          .disabled(model.phase == .connecting)
      }
      if !model.knownSources.isEmpty {
        Section(L10n.string("Per-Player Presets")) {
          ForEach(model.knownSources) { source in
            Picker(
              source.name,
              selection: Binding(
                get: { model.playerBinding(for: source.id.rawValue) },
                set: { model.setPlayerBinding(sourceID: source.id.rawValue, preset: $0) }
              )
            ) {
              Text(L10n.string("Default")).tag(Optional<EqualizerPreset>.none)
              ForEach(EqualizerPreset.allCases) { preset in
                Text(preset.displayName).tag(Optional(preset))
              }
            }
          }
        }
      }
      Button(L10n.string("Open Privacy Settings…"), action: model.openPrivacySettings)
    }

    private var statusText: String {
      switch model.phase {
      case .notConnected: L10n.string("Not connected")
      case .connecting: L10n.string("Waiting for your answer")
      case .disabled: L10n.string("Off")
      case .bypassedForCall: L10n.string("Bypassed (active call)")
      case .active: L10n.format("Active (%@)", model.activePreset.displayName)
      case .failed(let error): error.message
      }
    }
  }
#endif
