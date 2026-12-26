#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct WaveformView: View {
    let model: WaveformModel

    private static let dotCount = LevelMeter.defaultBarCount
    private static let barHeight: CGFloat = 44

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Label("Audio Waveform", systemImage: "waveform")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          // Symbols differ in height; a fixed row keeps the card from shifting between states.
          .frame(height: 16)
        Spacer(minLength: 4)
        display
          .frame(height: Self.barHeight)
          .frame(maxWidth: .infinity)
          .accessibilityHidden(!isCapturing)
        Spacer(minLength: 4)
        // Always reserves two lines, so a status change does not move the button.
        Text(statusText)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
          .frame(height: 30, alignment: .topLeading)
        HStack(spacing: 8) {
          actions
        }
        .frame(height: 28)
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .notchCard()
      .onAppear { model.setVisible(true) }
      .onDisappear { model.setVisible(false) }
    }

    private var isCapturing: Bool { model.phase == .capturing }

    /// Bars only while real levels exist. Every other state is a row of identical dots, which
    /// cannot be mistaken for audio.
    @ViewBuilder private var display: some View {
      if isCapturing {
        HStack(alignment: .center, spacing: 2) {
          ForEach(Array(model.levels.enumerated()), id: \.offset) { _, level in
            Capsule()
              .fill(.tint)
              .frame(height: max(3, Self.barHeight * CGFloat(level)))
              .frame(maxWidth: .infinity)
          }
        }
      } else {
        HStack(alignment: .center, spacing: 2) {
          ForEach(0..<Self.dotCount, id: \.self) { _ in
            Circle()
              .fill(.secondary.opacity(0.5))
              .frame(width: 3, height: 3)
              .frame(maxWidth: .infinity)
          }
        }
      }
    }

    private var statusText: String {
      switch model.phase {
      case .notConnected:
        "Press Connect to let Notch Hub listen to system audio."
      case .connecting:
        "Waiting for your answer in the macOS prompt…"
      case .hidden:
        "Waveform is paused while hidden."
      case .paused:
        "No supported player is playing. The waveform resumes when one does."
      case .capturing:
        if model.showsSilenceHint {
          "No audio received. Check System Settings › Privacy & Security › Screen & System Audio Recording"
        } else if model.levels.allSatisfy({ $0 == 0 }) {
          "Waiting for audio"
        } else {
          "Listening to system audio"
        }
      case .failed:
        "Audio capture could not start. It tries again when you reopen the notch."
      }
    }

    @ViewBuilder private var actions: some View {
      switch model.phase {
      case .notConnected, .connecting:
        Button("Connect", systemImage: "waveform", action: model.connect)
          .buttonStyle(.notchProminent)
          .disabled(model.phase == .connecting)
        if model.connectFailed {
          Text("Could not start audio capture.")
            .font(.caption2)
            .foregroundStyle(.red)
        }
      case .capturing where model.showsSilenceHint:
        Button("Open Settings", systemImage: "gearshape", action: model.openPrivacySettings)
          .buttonStyle(.notchProminent)
      case .failed:
        Button("Open Settings", systemImage: "gearshape", action: model.openPrivacySettings)
          .buttonStyle(.notch)
      case .hidden, .paused, .capturing:
        EmptyView()
      }
    }
  }
#endif
