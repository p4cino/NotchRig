#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// One row per metric: name, current value and a sparkline of the last minute.
  ///
  /// The view tells the model when it is on screen, which is what switches the one-second
  /// sampling on and off.
  struct SystemMonitorView: View {
    let model: SystemMonitorModel
    @State private var viewID = UUID()

    var body: some View {
      VStack(spacing: 2) {
        ForEach(MonitorMetric.allCases, id: \.self) { metric in
          row(for: metric)
        }
        thermalFooter
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .notchCard()
      .onAppear { model.viewDidAppear(viewID) }
      .onDisappear { model.viewDidDisappear(viewID) }
    }

    private func row(for metric: MonitorMetric) -> some View {
      let reading = reading(for: metric)
      let isOverloaded = model.overloads[metric] != nil
      let tint: Color = isOverloaded ? .orange : .accentColor
      return HStack(spacing: 12) {
        Label(metric.title, systemImage: metric.systemImage)
          .font(.caption.weight(.semibold))
          .foregroundStyle(isOverloaded ? .orange : .secondary)
          .frame(width: 92, alignment: .leading)
        VStack(alignment: .leading, spacing: 0) {
          Text(reading.primary)
            .font(.callout.weight(.medium).monospacedDigit())
          if let secondary = reading.secondary {
            Text(secondary)
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
        .frame(width: 148, height: 26, alignment: .leading)
        Sparkline(
          values: reading.history.values,
          capacity: reading.history.capacity,
          maxValue: reading.scale,
          tint: tint
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .lineLimit(1)
      .frame(maxHeight: .infinity)
    }

    private var thermalTint: Color {
      switch model.thermalState {
      case .nominal: .secondary
      case .fair: .yellow
      case .serious: .orange
      case .critical: .red
      }
    }

    private var thermalFooter: some View {
      HStack(spacing: 8) {
        Label(L10n.string("Thermal Pressure"), systemImage: model.thermalState.systemImage)
          .font(.caption.weight(.semibold))
          .foregroundStyle(thermalTint)
        Text(model.thermalState.label)
          .font(.caption2.weight(.semibold))
          .foregroundStyle(thermalTint)
          .padding(.horizontal, 6)
          .padding(.vertical, 1)
          .background(thermalTint.opacity(0.14), in: Capsule())
        Spacer(minLength: 8)
        Text(L10n.string("System pressure only (no °C or fan RPM)"))
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
      }
      .lineLimit(1)
    }

    private struct Reading {
      var primary = "—"
      var secondary: String?
      var history: RingBuffer<Double>
      var scale = 100.0
    }

    private func reading(for metric: MonitorMetric) -> Reading {
      let sample = model.sample
      switch metric {
      case .cpu:
        return percentReading(sample.cpu, history: model.cpuHistory)
      case .gpu:
        return percentReading(sample.gpu, history: model.gpuHistory)
      case .memory:
        var reading = Reading(history: model.memoryHistory)
        switch sample.memory {
        case .value(let memory):
          reading.primary = MetricFormatting.percent(memory.usedPercent ?? 0)
          reading.secondary = L10n.format(
            "%1$@ of %2$@",
            MetricFormatting.bytes(Double(memory.usedBytes)),
            MetricFormatting.bytes(Double(memory.totalBytes)))
        case .unavailable:
          reading.primary = L10n.string("n/a")
        case .seeding, .notSampled:
          break
        }
        return reading
      case .disk:
        var reading = Reading(history: model.diskHistory)
        switch sample.disk {
        case .value(let disk):
          reading.primary = MetricFormatting.percent(disk.usedPercent ?? 0)
          reading.secondary = L10n.format(
            "%@ free", MetricFormatting.bytes(Double(disk.availableBytes)))
        case .unavailable:
          reading.primary = L10n.string("n/a")
        case .seeding, .notSampled:
          break
        }
        return reading
      case .network:
        var reading = Reading(history: model.networkHistory)
        switch sample.network {
        case .value(let rate):
          reading.primary = "↓ \(MetricFormatting.bytesPerSecond(rate.receivedPerSecond))"
          reading.secondary = "↑ \(MetricFormatting.bytesPerSecond(rate.sentPerSecond))"
          // Scaled to the busiest second shown, with a floor so idle noise stays flat.
          reading.scale = max(100_000, reading.history.values.max() ?? 0)
        case .unavailable:
          reading.primary = L10n.string("n/a")
        case .seeding, .notSampled:
          break
        }
        return reading
      }
    }

    private func percentReading(
      _ measurement: MetricReading<Double>, history: RingBuffer<Double>
    ) -> Reading {
      var reading = Reading(history: history)
      switch measurement {
      case .value(let value): reading.primary = MetricFormatting.percent(value)
      case .unavailable: reading.primary = L10n.string("n/a")
      case .seeding, .notSampled: break
      }
      return reading
    }
  }
#endif
