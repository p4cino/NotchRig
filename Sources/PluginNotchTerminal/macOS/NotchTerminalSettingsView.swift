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
            Text(L10n.string("Shell Mode (/bin/zsh -c)"))
            Text(L10n.string("Off by default. Enables shell operators, pipes, and expansion."))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        if settings.values.shellModeEnabled {
          Label(
            L10n.string(
              "Commands run inside /bin/zsh -c. Only enable this when you need shell syntax."),
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.caption)
          .foregroundStyle(.orange)
        }

        Divider()

        VStack(alignment: .leading, spacing: 4) {
          Text(L10n.string("Working directory (empty uses $HOME)"))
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
            Button(L10n.string("Apply")) {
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
          L10n.format("Timeout: %lld s", settings.values.timeoutSeconds),
          value: $settings.values.timeoutSeconds,
          in: TerminalSettings.minimumTimeoutSeconds...TerminalSettings.maximumTimeoutSeconds,
          step: 5
        )

        Toggle(
          L10n.string("Hide input panel from screen capture"),
          isOn: $settings.values.hideInputFromScreenCapture)

        Toggle(isOn: $settings.values.saveOutputInHistory) {
          VStack(alignment: .leading, spacing: 2) {
            Text(L10n.string("Save truncated output in history (max 4 KiB per command)"))
            Text(L10n.string("Off by default so command outputs stay in memory only."))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        HStack {
          Button(L10n.string("Clear History"), role: .destructive) {
            model.clearHistory()
          }
          .disabled(model.history.isEmpty)
          Spacer()
          Text(L10n.format("%lld saved", model.history.count))
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        if model.recoveredFromDamage {
          Text(
            L10n.string(
              "Previous history file was unreadable and set aside as history.corrupt.json.")
          )
          .font(.caption)
          .foregroundStyle(.orange)
        }
      }
    }
  }
#endif
