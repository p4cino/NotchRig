#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct BatteryView: View {
    let model: BatteryModel

    var body: some View {
      if model.snapshot.hasBattery {
        HStack(spacing: 12) {
          summaryCard
          detailsCard
        }
      } else {
        desktopCard
      }
    }

    private var desktopCard: some View {
      VStack(spacing: 10) {
        Image(systemName: "powerplug.fill")
          .font(.system(size: 32, weight: .medium))
          .foregroundStyle(.secondary)
        Text(L10n.string("Connected to AC Power"))
          .font(.headline)
          .lineLimit(1)
        Text(L10n.string("No internal battery detected."))
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Button(L10n.string("Refresh"), systemImage: "arrow.clockwise", action: model.refresh)
          .padding(.top, 2)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .notchCard()
    }

    private var summaryCard: some View {
      let snapshot = model.snapshot
      let percentage = snapshot.percentage ?? 0
      return VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
          Image(systemName: snapshot.systemImage)
            .foregroundStyle(accentColor)
          Text(L10n.string("Battery"))
            .foregroundStyle(.secondary)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .frame(height: 16)

        Spacer(minLength: 4)

        Text("\(percentage)%")
          .font(.system(size: 40, weight: .medium, design: .rounded).monospacedDigit())
          .lineLimit(1)
          .minimumScaleFactor(0.6)

        chargeGauge(percentage: percentage)
          .padding(.top, 8)

        Spacer(minLength: 4)

        HStack(spacing: 8) {
          Text(snapshot.statusTitle)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          if snapshot.isLowPowerMode {
            Text(L10n.string("Low Power Mode"))
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.orange)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(.orange.opacity(0.16), in: Capsule())
              .lineLimit(1)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .notchCard()
    }

    private var detailsCard: some View {
      let snapshot = model.snapshot
      return VStack(alignment: .leading, spacing: 6) {
        detailRow(L10n.string("Power Source"), value: snapshot.powerSource.displayTitle)
        detailRow(L10n.string("Status"), value: snapshot.statusTitle)
        if let timeRemaining = snapshot.formattedTimeRemaining {
          detailRow(L10n.string("Time Remaining"), value: timeRemaining)
        }
        if let watts = snapshot.watts {
          let label =
            abs(watts) < 0.05
            ? L10n.string("Power")
            : (watts > 0 ? L10n.string("Charge Rate") : L10n.string("Power Draw"))
          detailRow(label, value: String(format: "%.1f W", abs(watts)))
        }
        detailRow(
          L10n.string("Low Power Mode"),
          value: snapshot.isLowPowerMode ? L10n.string("On") : L10n.string("Off"))
        Spacer(minLength: 4)
        Button(L10n.string("Refresh"), systemImage: "arrow.clockwise", action: model.refresh)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .notchCard()
    }

    private func chargeGauge(percentage: Int) -> some View {
      let fraction = min(1.0, max(0.0, Double(percentage) / 100.0))
      return ZStack(alignment: .leading) {
        Capsule()
          .fill(.white.opacity(0.12))
        if fraction > 0 {
          Capsule()
            .fill(accentColor)
            .scaleEffect(x: fraction, y: 1, anchor: .leading)
        }
      }
      .clipShape(.capsule)
      .frame(height: 8)
    }

    private func detailRow(_ title: String, value: String) -> some View {
      HStack {
        Text(title)
          .foregroundStyle(.secondary)
        Spacer(minLength: 8)
        Text(value)
          .fontWeight(.medium)
          .monospacedDigit()
      }
      .font(.caption)
      .lineLimit(1)
    }

    private var accentColor: Color {
      let snapshot = model.snapshot
      if snapshot.isCharging {
        return .green
      }
      if snapshot.isCriticalBattery {
        return .red
      }
      if snapshot.isLowBattery(threshold: model.preferences.lowBatteryThreshold)
        || snapshot.isLowPowerMode
      {
        return .orange
      }
      return .primary
    }
  }
#endif
