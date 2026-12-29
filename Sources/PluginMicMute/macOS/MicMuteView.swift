#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct MicMuteView: View {
    let model: MicMuteModel

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Label(L10n.string("Microphone"), systemImage: "mic")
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
            isMuted ? L10n.string("Unmute") : L10n.string("Mute"),
            systemImage: isMuted ? "mic.fill" : "mic.slash.fill",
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
      case .live: L10n.string("Live")
      case .muted: L10n.string("Muted")
      case .unavailable: L10n.string("No input device")
      }
    }

    private var errorText: String? {
      guard let error = model.lastError else { return nil }
      switch error {
      case .unavailable: return L10n.string("No microphone is available.")
      case .notSettable: return L10n.string("This microphone cannot be muted.")
      case .failed(let status): return L10n.format("macOS refused the change (%lld).", Int(status))
      }
    }
  }
#endif
