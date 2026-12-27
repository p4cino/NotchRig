#if os(macOS)
  import SwiftUI

  struct VoiceCaptureSettingsView: View {
    @Bindable var model: VoiceCaptureModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Picker("Language", selection: $model.preferences.language) {
          ForEach(VoiceLanguage.allCases) { language in
            Text(language.title).tag(language)
          }
        }

        Picker("Speech Engine", selection: $model.preferences.engine) {
          ForEach(VoiceEngineKind.allCases) { engine in
            Text(engine.title).tag(engine)
          }
        }

        if model.preferences.engine == .whisperCpp {
          TextField("whisper-cli absolute path", text: $model.preferences.whisperExecutablePath)
            .textFieldStyle(.roundedBorder)
          TextField("Model .bin absolute path", text: $model.preferences.whisperModelPath)
            .textFieldStyle(.roundedBorder)
          Text("Symlinks are rejected for security. Use the resolved real file paths.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }

        availabilityNote

        Toggle(
          "Use Apple Foundation Models for intent parsing",
          isOn: $model.preferences.useFoundationModels
        )
        Text("Falls back automatically to the deterministic PL/EN parser when unavailable.")
          .font(.caption2)
          .foregroundStyle(.secondary)

        Toggle("Enable global shortcut (⌥ Space)", isOn: $model.preferences.hotkeyEnabled)
        if model.hotkeyConflict {
          Text("Could not register ⌥ Space — another app may already use this shortcut.")
            .font(.caption2)
            .foregroundStyle(.orange)
        }

        Stepper(
          "Confirmation timeout: \(model.preferences.confirmationTimeoutSeconds)s",
          value: $model.preferences.confirmationTimeoutSeconds,
          in: VoiceCapturePreferences.timeoutRange,
          step: 5
        )
      }
    }

    @ViewBuilder private var availabilityNote: some View {
      switch model.engineAvailability {
      case .available:
        Label("Offline engine ready.", systemImage: "checkmark.circle")
          .font(.caption2)
          .foregroundStyle(.green)
      case .modelUnavailable(let locale):
        Label(
          "On-device speech model for \(locale) is not installed. No online fallback will be used.",
          systemImage: "exclamationmark.triangle"
        )
        .font(.caption2)
        .foregroundStyle(.orange)
      case .notConfigured:
        Label("Set both whisper-cli and .bin model paths above.", systemImage: "info.circle")
          .font(.caption2)
          .foregroundStyle(.secondary)
      case .invalidConfiguration(let reason):
        Label(reason, systemImage: "exclamationmark.triangle")
          .font(.caption2)
          .foregroundStyle(.orange)
      }
    }
  }
#endif
