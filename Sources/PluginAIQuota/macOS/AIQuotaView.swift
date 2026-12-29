#if os(macOS)
  import SwiftUI

  /// A bar per limit of every provider the user turned on.
  struct AIQuotaView: View {
    let model: AIQuotaModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        header
        if let notice = model.notice {
          Text(notice)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
      // Acknowledging is explicit. It used to run on `onDisappear`, which the notch triggers just by
      // hovering the menu bar, so a glance dismissed every warning unread and the alert could not
      // come back until usage fell below the threshold and crossed it again.
    }

    private var header: some View {
      HStack(spacing: 8) {
        Text("AI Quota")
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
        Spacer(minLength: 0)
        if QuotaProviderID.allCases.contains(where: { model.state(of: $0).status == .loading }) {
          ProgressView().controlSize(.small)
        }
        Button("Refresh", systemImage: "arrow.clockwise", action: model.refresh)
          .labelStyle(.iconOnly)
          .controlSize(.small)
      }
    }

    @ViewBuilder private var content: some View {
      let shown = QuotaProviderCatalog.supported.filter {
        model.configuration.readiness(of: $0) != .disabled
      }
      if shown.isEmpty {
        Label("Turn on a provider in Settings › Plugins.", systemImage: "gearshape")
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(shown) { provider in
              ProviderSection(model: model, provider: provider)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  private struct ProviderSection: View {
    let model: AIQuotaModel
    let provider: QuotaProviderID

    var body: some View {
      let state = model.state(of: provider)
      VStack(alignment: .leading, spacing: 4) {
        Text(provider.title)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .textCase(.uppercase)
          .lineLimit(1)
        if case .needsSetup(let what) = model.configuration.readiness(of: provider) {
          Label("Set \(what) in Settings › Plugins.", systemImage: "gearshape")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else {
          if case .failed(let reason) = state.status {
            Label(reason, systemImage: "exclamationmark.triangle")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          if let reading = state.reading {
            if reading.windows.isEmpty {
              Text(
                provider == .cursor
                  ? "No spend snapshot available. Set a monthly token budget to show local tokens."
                  : "No active window in the logs."
              )
              .font(.caption)
              .foregroundStyle(.secondary)
            }
            ForEach(reading.windows) { window in
              QuotaBar(
                window: window,
                isWarning: model.isRaised(provider, window: window.id),
                observedAt: reading.observedAt,
                fetchedAt: reading.fetchedAt,
                acknowledge: { model.acknowledgeAlerts() })
            }
          } else if state.status == .loading {
            ProgressView().controlSize(.small)
          }
        }
      }
    }
  }

  private struct QuotaBar: View {
    let window: QuotaWindow
    let isWarning: Bool
    let observedAt: Date
    let fetchedAt: Date
    let acknowledge: () -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(window.label)
            .font(.caption)
            .lineLimit(1)
          if isWarning {
            Label("High", systemImage: "exclamationmark.triangle.fill")
              .labelStyle(.titleAndIcon)
              .font(.caption2.weight(.semibold))
              .foregroundStyle(color)
              .lineLimit(1)
              .fixedSize()
              .accessibilityLabel("Usage is high")
            Button("Dismiss", action: acknowledge)
              .labelStyle(.iconOnly)
              .buttonStyle(.plain)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .help("Stop showing this warning")
              .accessibilityLabel("Dismiss warning")
          }
          Spacer(minLength: 0)
          Text("\(window.percent)%")
            .font(.caption.monospacedDigit().weight(.medium))
        }
        GeometryReader { proxy in
          ZStack(alignment: .leading) {
            Capsule().fill(.quaternary)
            Capsule()
              .fill(color)
              .frame(width: proxy.size.width * min(window.usedFraction, 1))
          }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(window.label)
        .accessibilityValue("\(window.percent) percent used")
        Text(caption)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }

    private var color: Color {
      if window.usedFraction >= 1 { return .red }
      return isWarning ? .orange : .accentColor
    }

    private var caption: String {
      var parts: [String] = []
      if let detail = window.detail { parts.append(detail) }
      if fetchedAt.timeIntervalSince(observedAt) > 600 {
        parts.append("as of \(observedAt.formatted(date: .abbreviated, time: .shortened))")
      }
      if let resetsAt = window.resetsAt {
        parts.append("resets \(resetsAt.formatted(date: .abbreviated, time: .shortened))")
      }
      return parts.joined(separator: " · ")
    }
  }
#endif
