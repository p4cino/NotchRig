#if os(macOS)
  import SwiftUI

  struct NotchTerminalSettingsView: View {
    let model: NotchTerminalModel

    @State private var directoryDraft: String
    @State private var directoryError: String?

    init(model: NotchTerminalModel) {
      self.model = model
      _directoryDraft = State(initialValue: model.settings.values.workingDirectory)
    }

    var body: some View {
      @Bindable var settings = model.settings

      VStack(alignment: .leading, spacing: 12) {
        Toggle(isOn: $settings.values.shellModeEnabled) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Shell Mode (/bin/zsh -c)")
            Text("Off by default. Enables shell operators, pipes, and expansion.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        if settings.values.shellModeEnabled {
          Label(
            "Commands run inside /bin/zsh -c. Only enable this when you need shell syntax.",
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.caption)
          .foregroundStyle(.orange)
        }

        Divider()

        VStack(alignment: .leading, spacing: 4) {
          Text("Working directory (empty uses $HOME)")
            .font(.caption)
            .foregroundStyle(.secondary)
          HStack {
            TextField(
              TerminalEnvironment.defaultWorkingDirectory(
                from: ProcessInfo.processInfo.environment),
              text: $directoryDraft
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(.caption, design: .monospaced))
            Button("Apply") {
              directoryError = model.updateWorkingDirectory(directoryDraft)
            }
          }
          if let directoryError {
            Text(directoryError)
              .font(.caption)
              .foregroundStyle(.red)
          }
        }

        Stepper(
          "Timeout: \(settings.values.timeoutSeconds) s",
          value: $settings.values.timeoutSeconds,
          in: TerminalSettings.minimumTimeoutSeconds...TerminalSettings.maximumTimeoutSeconds,
          step: 5
        )

        Toggle(
          "Hide input panel from screen capture", isOn: $settings.values.hideInputFromScreenCapture)

        Toggle(isOn: $settings.values.saveOutputInHistory) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Save truncated output in history (max 4 KiB per command)")
            Text("Off by default so command outputs stay in memory only.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        HStack {
          Button("Clear History", role: .destructive) {
            model.clearHistory()
          }
          .disabled(model.history.isEmpty)
          Spacer()
          Text("\(model.history.count) saved")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        if model.recoveredFromDamage {
          Text("Previous history file was unreadable and set aside as history.corrupt.json.")
            .font(.caption)
            .foregroundStyle(.orange)
        }
      }
    }
  }
#endif
