#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct MicMuteView: View {
    let model: MicMuteModel

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Label("Microphone", systemImage: "mic")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          // Symbols differ in height; a fixed row keeps the card from shifting between states.
          .frame(height: 16)
        Spacer(minLength: 4)
        Text(statusText)
          .font(.system(size: 32, weight: .medium, design: .rounded))
          .foregroundStyle(model.state == .unavailable ? .secondary : .primary)
          .minimumScaleFactor(0.5)
        Spacer(minLength: 4)
        // Always reserves its line, so an error appearing does not move the button.
        Text(errorText ?? " ")
          .font(.caption2)
          .foregroundStyle(.red)
          .frame(height: 14)
        HStack(spacing: 8) {
          Button(
            isMuted ? "Unmute" : "Mute", systemImage: isMuted ? "mic.fill" : "mic.slash.fill",
            action: model.toggle
          )
          .buttonStyle(.notchProminent)
          .disabled(model.state == .unavailable)
        }
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .notchCard()
    }

    private var isMuted: Bool { model.state == .muted }

    private var statusText: String {
      switch model.state {
      case .live: "Live"
      case .muted: "Muted"
      case .unavailable: "No input device"
      }
    }

    private var errorText: String? {
      guard let error = model.lastError else { return nil }
      switch error {
      case .unavailable: return "No microphone is available."
      case .notSettable: return "This microphone cannot be muted."
      case .failed(let status): return "macOS refused the change (\(status))."
      }
    }
  }
#endif
