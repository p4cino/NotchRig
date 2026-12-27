#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct ShortcutsView: View {
    @Bindable var model: ShortcutsModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Shortcuts")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Spacer()
          if let running = model.runningShortcut {
            Button {
              model.cancelRunning()
            } label: {
              Label("Cancel \(running)", systemImage: "stop.fill")
            }
            .buttonStyle(.notch)
            .controlSize(.small)
          }
          Button {
            model.refreshShortcuts()
          } label: {
            if model.isRefreshing {
              ProgressView()
                .controlSize(.small)
            } else {
              Image(systemName: "arrow.clockwise")
            }
          }
          .buttonStyle(.notch)
          .controlSize(.small)
          .disabled(model.isRefreshing)
          .help("Refresh shortcuts list")
        }

        if !model.pinnedNames.isEmpty {
          pinnedSection
        }

        if let status = model.lastStatus {
          statusView(status)
        }

        if model.availableShortcuts.isEmpty {
          Text(
            model.isRefreshing
              ? "Loading shortcuts…"
              : "No shortcuts loaded yet. Click refresh to load from Apple Shortcuts."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        } else {
          availableSection
        }
      }
      .onAppear {
        model.onViewAppear()
      }
    }

    private var pinnedSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text("Pinned")
          .font(.caption2.weight(.medium))
          .foregroundStyle(.secondary)
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 120), spacing: 6)],
          spacing: 6
        ) {
          ForEach(model.pinnedNames, id: \.self) { name in
            Button {
              model.runShortcut(name)
            } label: {
              HStack(spacing: 4) {
                Image(systemName: model.runningShortcut == name ? "hourglass" : "play.fill")
                  .font(.caption2)
                Text(name)
                  .lineLimit(1)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.notchProminent)
            .controlSize(.small)
            .disabled(model.runningShortcut != nil)
          }
        }
      }
      .notchCard()
    }

    private var availableSection: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(model.availableShortcuts, id: \.self) { name in
            HStack(spacing: 6) {
              Text(name)
                .font(.caption)
                .lineLimit(1)
              Spacer(minLength: 4)
              Button {
                model.togglePin(name)
              } label: {
                Image(systemName: model.isPinned(name) ? "pin.fill" : "pin")
              }
              .buttonStyle(.plain)
              .font(.caption2)
              .foregroundStyle(model.isPinned(name) ? .yellow : .secondary)
              .help(model.isPinned(name) ? "Unpin shortcut" : "Pin shortcut")

              Button {
                model.runShortcut(name)
              } label: {
                Image(systemName: "play.fill")
              }
              .buttonStyle(.notch)
              .controlSize(.small)
              .disabled(model.runningShortcut != nil)
              .help("Run shortcut")
            }
          }
        }
      }
      .frame(maxHeight: 120)
    }

    @ViewBuilder
    private func statusView(_ status: ShortcutsStatus) -> some View {
      switch status {
      case .succeeded(let name, let output):
        Text(output.isEmpty ? "Finished: \(name)" : "\(name): \(output)")
          .font(.caption2)
          .foregroundStyle(.green)
          .lineLimit(2)
      case .failed(let name, let message):
        Text("\(name) failed: \(message)")
          .font(.caption2)
          .foregroundStyle(.red)
          .lineLimit(2)
      case .cancelled(let name):
        Text("Cancelled: \(name)")
          .font(.caption2)
          .foregroundStyle(.secondary)
      case .listFailed(let message):
        Text("Refresh failed: \(message)")
          .font(.caption2)
          .foregroundStyle(.orange)
          .lineLimit(2)
      case .invalidName:
        Text("Invalid shortcut name.")
          .font(.caption2)
          .foregroundStyle(.red)
      case .busy(let runningName):
        Text("Already running: \(runningName)")
          .font(.caption2)
          .foregroundStyle(.orange)
      }
    }
  }

  struct ShortcutsSettingsView: View {
    @Bindable var model: ShortcutsModel

    var body: some View {
      Form {
        LabeledContent("Pinned Shortcuts", value: "\(model.pinnedNames.count)")
        if !model.pinnedNames.isEmpty {
          ForEach(model.pinnedNames, id: \.self) { name in
            HStack {
              Text(name)
              Spacer()
              Button("Unpin") {
                model.togglePin(name)
              }
              .buttonStyle(.borderless)
            }
          }
        }
        Button("Refresh Shortcuts List") {
          model.refreshShortcuts()
        }
        .disabled(model.isRefreshing)
        Text(
          "Runs /usr/bin/shortcuts directly without a shell. Shortcuts are loaded lazily only when you open the tab or press Refresh."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }
#endif
