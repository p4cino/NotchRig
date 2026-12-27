#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct EqualizerView: View {
    let model: EqualizerModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        header
        statusBanner
        presetRow
        bandSliders
        if !model.isConnected {
          connectFooter
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .notchCard()
    }

    private var header: some View {
      HStack(spacing: 6) {
        Label("Equalizer", systemImage: "slider.horizontal.3")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        if model.phase == .bypassedForCall {
          Text("Call Bypass")
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.orange.opacity(0.2), in: Capsule())
            .foregroundStyle(.orange)
        }
        Spacer()
        Button("Flat", action: model.resetFlat)
          .buttonStyle(.notch)
          .controlSize(.mini)
        Toggle(
          "Enabled",
          isOn: Binding(
            get: { model.preferences.isEnabled },
            set: { model.setEnabled($0) }
          )
        )
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
        .accessibilityLabel("Equalizer Enabled")
      }
    }

    @ViewBuilder private var statusBanner: some View {
      switch model.phase {
      case .bypassedForCall:
        Label(
          "Bypassed automatically while a call is using your microphone.",
          systemImage: "phone.fill"
        )
        .font(.caption2)
        .foregroundStyle(.orange)
      case .failed(let error):
        Label(error.message, systemImage: "exclamationmark.triangle")
          .font(.caption2)
          .foregroundStyle(error == .unsupportedOutputDevice ? .orange : .red)
      case .active:
        if model.externallyExcludedProcessCount > 0 {
          Label(
            "Apps adjusted in Per-App Audio bypass EQ while routed there.",
            systemImage: "info.circle"
          )
          .font(.caption2)
          .foregroundStyle(.secondary)
        }
      case .notConnected, .connecting, .disabled:
        EmptyView()
      }
    }

    private var presetRow: some View {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          ForEach(EqualizerPreset.allCases) { preset in
            Button(preset.displayName) {
              model.selectPreset(preset)
            }
            .buttonStyle(model.activePreset == preset ? .notchProminent : .notch)
            .controlSize(.mini)
          }
        }
      }
    }

    private var bandSliders: some View {
      let gains = model.currentGains
      return HStack(alignment: .center, spacing: 8) {
        ForEach(EqualizerBand.all) { band in
          let gain = gains[band.index]
          VStack(spacing: 2) {
            Text(String(format: "%+.0f", gain))
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
            Slider(
              value: Binding(
                get: { gain },
                set: { model.setBandGain(index: band.index, db: $0) }
              ),
              in: EqualizerBand.minGainDB...EqualizerBand.maxGainDB
            )
            .accessibilityLabel("\(band.label) band gain")
            Text(band.label)
              .font(.system(size: 9))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .frame(maxWidth: .infinity)
        }
      }
    }

    private var connectFooter: some View {
      HStack(spacing: 8) {
        Button("Connect", systemImage: "slider.horizontal.3", action: model.connect)
          .buttonStyle(.notchProminent)
          .disabled(model.phase == .connecting)
        Text(
          model.phase == .connecting
            ? "Waiting for macOS prompt…"
            : model.connectFailed
              ? "Could not start audio capture."
              : "Press Connect to apply EQ to system audio."
        )
        .font(.caption2)
        .foregroundStyle(model.connectFailed ? .red : .secondary)
      }
    }
  }
#endif
