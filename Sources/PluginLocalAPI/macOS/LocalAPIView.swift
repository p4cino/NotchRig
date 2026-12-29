#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  struct LocalAPIView: View {
    let coordinator: LocalAPICoordinator
    @State private var didCopyExample = false

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        headerRow
        ScrollView(.vertical) {
          if coordinator.activities.isEmpty {
            emptyState
          } else {
            LazyVStack(alignment: .leading, spacing: 6) {
              ForEach(coordinator.activities) { activity in
                LocalActivityRowView(activity: activity) {
                  coordinator.endActivity(key: activity.key)
                }
              }
            }
            .padding(.bottom, 2)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        footerRow
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var headerRow: some View {
      HStack(spacing: 8) {
        Label(L10n.string("Local API"), systemImage: "terminal")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)

        statusBadge

        if !coordinator.activities.isEmpty {
          Text("\(coordinator.activities.count)/\(LocalAPIProtocol.maxActiveActivities)")
            .font(.caption2.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.12), in: Capsule())
            .foregroundStyle(.primary)
        }

        Spacer(minLength: 8)

        if !coordinator.activities.isEmpty {
          Button(L10n.string("Clear All"), action: coordinator.clearAll)
            .controlSize(.small)
        }
      }
      .frame(height: 22)
    }

    private var statusBadge: some View {
      HStack(spacing: 4) {
        Circle()
          .fill(statusColor)
          .frame(width: 6, height: 6)
        Text(statusLabel)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }

    private var statusColor: Color {
      switch coordinator.serverStatus {
      case .listening: .green
      case .failed: .red
      case .stopped: .secondary
      }
    }

    private var statusLabel: String {
      switch coordinator.serverStatus {
      case .listening: L10n.string("Listening")
      case .failed: L10n.string("Error")
      case .stopped: L10n.string("Stopped")
      }
    }

    private var emptyState: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(systemName: "terminal")
            .foregroundStyle(.secondary)
          Text(
            isFailed
              ? L10n.string("Socket server unavailable")
              : L10n.string("No active script activities")
          )
          .font(.callout.weight(.medium))
        }
        if case .failed(let message) = coordinator.serverStatus {
          Text(message)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          Text(
            L10n.string(
              "Publish Live Activities from scripts using notchctl or NDJSON over the same-UID Unix socket."
            )
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        Text(coordinator.exampleCommand)
          .font(.caption2.monospaced())
          .foregroundStyle(.tertiary)
          .lineLimit(2)
          .truncationMode(.tail)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .notchCard()
    }

    private var footerRow: some View {
      HStack(spacing: 8) {
        Text(footerText)
          .font(.caption2.monospaced())
          .foregroundStyle(isFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

        Button(
          didCopyExample ? L10n.string("Copied") : L10n.string("Copy Example"),
          systemImage: "doc.on.doc"
        ) {
          copyExample()
        }
        .controlSize(.small)
      }
      .frame(height: 22)
    }

    private var footerText: String {
      if case .failed(let message) = coordinator.serverStatus {
        return message
      }
      return coordinator.socketPath
    }

    private var isFailed: Bool {
      if case .failed = coordinator.serverStatus {
        return true
      }
      return false
    }

    private func copyExample() {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setString(coordinator.exampleCommand, forType: .string)
      didCopyExample = true
    }
  }

  private struct LocalActivityRowView: View {
    let activity: LocalActivitySnapshot
    let onEnd: () -> Void

    var body: some View {
      HStack(spacing: 8) {
        Image(systemName: activity.systemImage)
          .font(.caption)
          .foregroundStyle(activity.priority == .timeSensitive ? Color.orange : Color.accentColor)
          .frame(width: 18)

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(activity.title)
              .font(.caption.weight(.medium))
              .lineLimit(1)
              .truncationMode(.tail)
            Text(activity.key)
              .font(.caption2.monospaced())
              .foregroundStyle(.tertiary)
              .lineLimit(1)
              .truncationMode(.middle)
            if activity.priority == .timeSensitive {
              Text(L10n.string("Time Sensitive"))
                .font(.caption2)
                .foregroundStyle(.orange)
                .lineLimit(1)
            }
          }
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

          HStack(spacing: 8) {
            Text(valueSummary)
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.tail)

            if let expiresAt = activity.expiresAt {
              HStack(spacing: 3) {
                Text(L10n.string("TTL"))
                Text(expiresAt, style: .relative)
              }
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.tertiary)
              .lineLimit(1)
            }
          }
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

        Button(L10n.string("End"), systemImage: "xmark", action: onEnd)
          .labelStyle(.iconOnly)
          .controlSize(.small)
          .help(L10n.string("End activity"))
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(.white.opacity(0.07))
      }
    }

    private var valueSummary: String {
      switch activity.kind {
      case .text:
        activity.text ?? ""
      case .progress:
        "\(Int(((activity.value ?? 0) * 100).rounded()))%"
      case .countdown:
        if let endsAt = activity.endsAt {
          L10n.format("Countdown until %@", endsAt.formatted(date: .omitted, time: .standard))
        } else {
          L10n.string("Countdown")
        }
      case .elapsed:
        if let startsAt = activity.startsAt {
          L10n.format("Elapsed since %@", startsAt.formatted(date: .omitted, time: .standard))
        } else {
          L10n.string("Elapsed")
        }
      }
    }
  }
#endif
