#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct NotchTerminalView: View {
    let model: NotchTerminalModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        header
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 10) {
            outputSection
            if !model.settings.values.pinnedCommands.isEmpty {
              pinnedSection
            }
            if !model.history.isEmpty {
              historySection
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
      HStack(spacing: 8) {
        Button {
          model.presentCommandInput()
        } label: {
          Label(L10n.string("Run Command…"), systemImage: "terminal")
        }
        .buttonStyle(.notchProminent)
        .disabled(model.isRunning)

        if model.isRunning {
          Button(role: .destructive) {
            model.stopRunningCommand()
          } label: {
            Label(L10n.string("Stop"), systemImage: "stop.fill")
          }
          .buttonStyle(.notchProminent)
        }

        Spacer(minLength: 8)

        if model.settings.values.shellModeEnabled {
          Label(L10n.string("Shell"), systemImage: "exclamationmark.triangle.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
        }

        if model.hasCopyableOutput {
          Button {
            model.copyOutput()
          } label: {
            Image(systemName: "doc.on.doc")
          }
          .controlSize(.small)
          .help(L10n.string("Copy output"))
        }

        if !model.history.isEmpty {
          Button(role: .destructive) {
            model.clearHistory()
          } label: {
            Image(systemName: "trash")
          }
          .controlSize(.small)
          .help(L10n.string("Clear history"))
        }
      }
    }

    private var outputSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          if let command = model.activeCommand ?? model.lastCommand {
            Text(TerminalOutputSanitizer.singleLinePreview(command, maxLength: 48))
              .font(.caption.monospaced().weight(.medium))
              .lineLimit(1)
          } else {
            Text(model.effectiveWorkingDirectory)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.head)
          }
          Spacer()
          if model.outputWasTruncated {
            Text(L10n.string("Last 256 KiB"))
              .font(.caption2)
              .foregroundStyle(.orange)
          }
          if let code = model.lastExitCode {
            Text(L10n.format("Exit %d", code))
              .font(.caption2.monospaced())
              .foregroundStyle(code == 0 ? Color.secondary : Color.red)
          }
          if let cmd = model.lastCommand, !model.isRunning {
            Button {
              model.pinCommand(cmd, usedShellMode: model.lastUsedShellMode)
            } label: {
              Image(systemName: "pin")
            }
            .controlSize(.small)
            .help(L10n.string("Pin command"))
          }
        }

        if !model.outputText.isEmpty {
          ScrollView {
            Text(model.outputText)
              .font(.caption.monospaced())
              .frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
          }
          .frame(maxHeight: 140)
          if let status = model.statusMessage {
            Text(status)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
        } else if model.isRunning {
          Text(model.statusMessage ?? L10n.string("Running…"))
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if let status = model.statusMessage {
          Text(status)
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          Text(L10n.string("No output yet. Press Run Command… to execute a command."))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .notchCard()
    }

    private var pinnedSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(L10n.string("Pinned"))
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(model.settings.values.pinnedCommands) { pinned in
              HStack(spacing: 4) {
                Button {
                  _ = model.runPinned(pinned)
                } label: {
                  Text(TerminalOutputSanitizer.singleLinePreview(pinned.command, maxLength: 24))
                    .font(.caption.monospaced())
                }
                .controlSize(.small)
                .disabled(model.isRunning)

                Button {
                  model.unpinCommand(id: pinned.id)
                } label: {
                  Image(systemName: "xmark")
                    .font(.caption2)
                }
                .controlSize(.small)
                .help(L10n.string("Unpin"))
              }
            }
          }
        }
      }
    }

    private var historySection: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(L10n.string("Recent"))
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        ForEach(model.history.prefix(4)) { entry in
          HStack(spacing: 6) {
            Text(TerminalOutputSanitizer.singleLinePreview(entry.command, maxLength: 36))
              .font(.caption.monospaced())
              .lineLimit(1)
            Spacer()
            if entry.usedShellMode {
              Image(systemName: "terminal.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
                .help(L10n.string("Shell Mode"))
            }
            Text("\(entry.exitCode)")
              .font(.caption2.monospaced())
              .foregroundStyle(entry.exitCode == 0 ? Color.secondary : Color.red)
            if entry.outputPreview != nil {
              Button {
                model.copyHistoryOutput(entry)
              } label: {
                Image(systemName: "doc.on.doc")
              }
              .controlSize(.small)
              .help(L10n.string("Copy saved output"))
            }
            Button {
              _ = model.runHistoryEntry(entry)
            } label: {
              Image(systemName: "play.fill")
            }
            .controlSize(.small)
            .disabled(model.isRunning)
            .help(L10n.string("Run again"))
          }
        }
      }
      .notchCard()
    }
  }
#endif
