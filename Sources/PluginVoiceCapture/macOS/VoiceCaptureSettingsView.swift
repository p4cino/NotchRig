#if os(macOS)
  import SwiftUI

  struct VoiceCaptureSettingsView: View {
    @Bindable var model: VoiceCaptureModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Picker(L10n.string("Language"), selection: $model.preferences.language) {
          ForEach(VoiceLanguage.allCases) { language in
            Text(language.title).tag(language)
          }
        }

        Picker(L10n.string("Speech Engine"), selection: $model.preferences.engine) {
          ForEach(VoiceEngineKind.allCases) { engine in
            Text(engine.title).tag(engine)
          }
        }

        if model.preferences.engine == .whisperCpp {
          TextField(
            L10n.string("whisper-cli absolute path"), text: $model.preferences.whisperExecutablePath
          )
          .textFieldStyle(.roundedBorder)
          TextField(
            L10n.string("Model .bin absolute path"), text: $model.preferences.whisperModelPath
          )
          .textFieldStyle(.roundedBorder)
          Text(
            L10n.string("Symlinks are rejected for security. Use the resolved real file paths.")
          )
          .font(.caption2)
          .foregroundStyle(.secondary)

          whisperModelsSection
        }

        availabilityNote

        Toggle(
          L10n.string("Use Apple Foundation Models for intent parsing and summaries"),
          isOn: $model.preferences.useFoundationModels
        )
        Text(
          L10n.string(
            "Commands fall back to the deterministic PL/EN parser when the model is unavailable. A summary never does by itself: you choose the plain summary."
          )
        )
        .font(.caption2)
        .foregroundStyle(.secondary)

        Toggle(
          L10n.string("Enable global shortcut (⌥ Space)"), isOn: $model.preferences.hotkeyEnabled)
        if model.hotkeyConflict {
          Text(
            L10n.string("Could not register ⌥ Space — another app may already use this shortcut.")
          )
          .font(.caption2)
          .foregroundStyle(.orange)
        }

        VoiceInsertSettingsSection(insertion: model.insertion)

        Stepper(
          L10n.format("Confirmation timeout: %llds", model.preferences.confirmationTimeoutSeconds),
          value: $model.preferences.confirmationTimeoutSeconds,
          in: VoiceCapturePreferences.timeoutRange,
          step: 5
        )
      }
    }

    @ViewBuilder private var whisperModelsSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(L10n.string("Whisper Models"))
          .font(.caption.weight(.semibold))
        Text(VoiceModelCatalog.disclosureText)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)

        ForEach(model.modelManager.catalog) { spec in
          modelRow(spec)
        }
      }
      .padding(.top, 4)
    }

    @ViewBuilder private func modelRow(_ spec: VoiceModelSpec) -> some View {
      let state = model.modelManager.state(for: spec)
      let isSelected = model.modelManager.isSelected(
        spec, currentModelPath: model.preferences.whisperModelPath)
      let otherBusy = model.modelManager.isBusy && model.modelManager.activeModelID != spec.id

      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 1) {
            Text(spec.displayName)
              .font(.caption.weight(.medium))
            Text(modelSubtitle(spec: spec, state: state, isSelected: isSelected))
              .font(.caption2)
              .foregroundStyle(subtitleColor(state: state, isSelected: isSelected))
              .lineLimit(2)
          }

          Spacer(minLength: 8)

          switch state {
          case .idle, .failed:
            Button(L10n.string("Download")) {
              model.modelManager.download(spec)
            }
            .controlSize(.small)
            .disabled(otherBusy)

          case .downloading:
            Button(L10n.string("Cancel")) {
              model.modelManager.cancel(spec)
            }
            .controlSize(.small)

          case .verifying:
            ProgressView()
              .controlSize(.small)

          case .installed:
            if isSelected {
              Text(L10n.string("Active"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
            } else {
              Button(L10n.string("Use")) {
                model.modelManager.use(spec)
              }
              .controlSize(.small)
            }
            Button(L10n.string("Delete"), role: .destructive) {
              model.modelManager.delete(
                spec, currentModelPath: model.preferences.whisperModelPath)
            }
            .controlSize(.small)
          }
        }

        if case .downloading(let progress, let bytesReceived) = state {
          ProgressView(value: progress)
            .progressViewStyle(.linear)
          Text(
            "\(Self.formatBytes(bytesReceived)) / \(Self.formatBytes(spec.exactBytes))"
          )
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 2)
    }

    private func modelSubtitle(
      spec: VoiceModelSpec,
      state: VoiceModelState,
      isSelected: Bool
    ) -> String {
      switch state {
      case .idle:
        return "\(spec.fileName) · ~\(spec.approximateMB) MB"
      case .downloading:
        return L10n.format("%@ · Downloading…", spec.fileName)
      case .verifying:
        return L10n.format("%@ · Verifying SHA-256…", spec.fileName)
      case .installed:
        return isSelected
          ? L10n.format(
            "%@ · Installed (%@) · Selected", spec.fileName, Self.formatBytes(spec.exactBytes))
          : L10n.format("%@ · Installed (%@)", spec.fileName, Self.formatBytes(spec.exactBytes))
      case .failed(let message):
        return message
      }
    }

    private func subtitleColor(state: VoiceModelState, isSelected: Bool) -> Color {
      switch state {
      case .failed: .orange
      case .installed: isSelected ? .green : .secondary
      case .idle, .downloading, .verifying: .secondary
      }
    }

    private static func formatBytes(_ count: Int64) -> String {
      ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    @ViewBuilder private var availabilityNote: some View {
      switch model.engineAvailability {
      case .available:
        Label(L10n.string("Offline engine ready."), systemImage: "checkmark.circle")
          .font(.caption2)
          .foregroundStyle(.green)
      case .modelUnavailable(let locale):
        Label(
          L10n.format(
            "On-device speech model for %@ is not installed. No online fallback will be used.",
            locale),
          systemImage: "exclamationmark.triangle"
        )
        .font(.caption2)
        .foregroundStyle(.orange)
      case .notConfigured:
        Label(
          L10n.string("Set both whisper-cli and .bin model paths above."),
          systemImage: "info.circle"
        )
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
