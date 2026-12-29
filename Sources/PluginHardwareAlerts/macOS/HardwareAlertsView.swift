#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The active alerts, each with its full sentence and a Dismiss button.
  struct HardwareAlertsView: View {
    let model: HardwareAlertsModel

    var body: some View {
      if model.alerts.isEmpty {
        quietCard
      } else {
        VStack(spacing: 8) {
          ForEach(model.alerts) { alert in
            alertCard(alert)
          }
          Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
    }

    private var quietCard: some View {
      VStack(spacing: 10) {
        Image(systemName: "checkmark.circle")
          .font(.system(size: 32, weight: .medium))
          .foregroundStyle(.secondary)
        Text(L10n.string("No Hardware Alerts"))
          .font(.headline)
          .lineLimit(1)
        Text(watchSummary)
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .lineLimit(2)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .notchCard()
    }

    private var watchSummary: String {
      switch (model.preferences.checksCharger, model.preferences.checksUSB) {
      case (true, true): L10n.string("Watching the charger and USB link speeds.")
      case (true, false): L10n.string("Watching the charger.")
      case (false, true): L10n.string("Watching USB link speeds.")
      case (false, false): L10n.string("Both checks are off in Settings.")
      }
    }

    private func alertCard(_ alert: HardwareAlert) -> some View {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: alert.systemImage)
          .font(.title3)
          .foregroundStyle(.orange)
          .frame(width: 24)
        VStack(alignment: .leading, spacing: 4) {
          Text(alert.title)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
          Text(alert.message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Button(L10n.string("Dismiss")) { model.dismiss(alert) }
          .buttonStyle(.notch)
          .controlSize(.small)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .notchCard()
    }
  }
#endif
