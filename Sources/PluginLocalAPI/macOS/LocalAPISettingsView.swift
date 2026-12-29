#if os(macOS)
  import AppKit
  import SwiftUI

  struct LocalAPISettingsView: View {
    let coordinator: LocalAPICoordinator
    @State private var didCopyExample = false

    var body: some View {
      LabeledContent(L10n.string("Status")) {
        HStack(spacing: 6) {
          Circle()
            .fill(statusColor)
            .frame(width: 7, height: 7)
          Text(statusTitle)
        }
      }

      if case .failed(let message) = coordinator.serverStatus {
        Text(message)
          .font(.caption)
          .foregroundStyle(.red)
          .textSelection(.enabled)
      }

      LabeledContent(L10n.string("Active activities")) {
        Text("\(coordinator.activities.count) / \(LocalAPIProtocol.maxActiveActivities)")
          .monospacedDigit()
      }

      VStack(alignment: .leading, spacing: 4) {
        Text(L10n.string("Socket path"))
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
        Text(coordinator.socketPath)
          .font(.caption.monospaced())
          .textSelection(.enabled)
      }

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text(L10n.string("Example notchctl command"))
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
          Spacer()
          Button(didCopyExample ? L10n.string("Copied") : L10n.string("Copy")) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(coordinator.exampleCommand, forType: .string)
            didCopyExample = true
          }
          .controlSize(.small)
        }
        Text(coordinator.exampleCommand)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
      }

      Text(
        L10n.string(
          "The socket uses mode 0600 inside a 0700 directory and accepts only connections from your user account. Script priorities are capped at Time Sensitive and cannot bypass Focus filters. Override the socket path with NOTCH_API_SOCKET."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }

    private var statusColor: Color {
      switch coordinator.serverStatus {
      case .listening: .green
      case .failed: .red
      case .stopped: .secondary
      }
    }

    private var statusTitle: String {
      switch coordinator.serverStatus {
      case .listening: L10n.string("Listening")
      case .failed: L10n.string("Failed")
      case .stopped: L10n.string("Stopped")
      }
    }
  }
#endif
