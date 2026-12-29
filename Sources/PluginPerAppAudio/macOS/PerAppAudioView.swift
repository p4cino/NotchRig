#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct PerAppAudioView: View {
    let model: PerAppAudioModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        header
        switch model.phase {
        case .notConnected, .connecting:
          disconnectedBody
        case .connected:
          connectedBody
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .notchCard()
    }

    private var header: some View {
      HStack(spacing: 6) {
        Label(L10n.string("Per-App Audio"), systemImage: "slider.vertical.3")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Spacer()
        if model.isConnected && !model.preferences.appPreferences.isEmpty {
          Button(L10n.string("Reset"), action: model.resetAll)
            .buttonStyle(.notch)
            .controlSize(.mini)
        }
      }
    }

    private var disconnectedBody: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(
          model.phase == .connecting
            ? L10n.string("Waiting for your answer in the macOS prompt…")
            : L10n.string(
              "Press Connect to control per-app volume and mute with Core Audio Process Taps.")
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        HStack(spacing: 8) {
          Button(L10n.string("Connect"), systemImage: "slider.vertical.3", action: model.connect)
            .buttonStyle(.notchProminent)
            .disabled(model.phase == .connecting)
          if model.connectFailed {
            Text(L10n.string("Could not start audio capture."))
              .font(.caption2)
              .foregroundStyle(.red)
          }
        }
      }
    }

    private var connectedBody: some View {
      VStack(alignment: .leading, spacing: 6) {
        if model.isOutputUnsupported {
          Label(
            L10n.string(
              "Duplex or virtual output detected; routing paused to protect your microphone."),
            systemImage: "exclamationmark.triangle"
          )
          .font(.caption2)
          .foregroundStyle(.orange)
        }
        if model.processes.isEmpty {
          Text(L10n.string("No audio apps detected yet."))
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          ScrollView {
            VStack(spacing: 6) {
              ForEach(model.processes) { app in
                appRow(app)
              }
            }
          }
          .frame(maxHeight: 150)
        }
      }
    }

    private func appRow(_ app: AudioProcessInfo) -> some View {
      let currentVolume = model.volume(for: app.bundleID)
      let muted = model.isMuted(for: app.bundleID)
      let error = model.tapErrors[app.bundleID]
      return VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 8) {
          Button {
            model.toggleMute(for: app.bundleID)
          } label: {
            Image(systemName: muted || currentVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2")
              .frame(width: 16)
          }
          .buttonStyle(.notch)
          .accessibilityLabel(
            muted
              ? L10n.format("Unmute %@", app.displayName)
              : L10n.format("Mute %@", app.displayName))

          Text(app.displayName)
            .font(.caption)
            .lineLimit(1)
            .frame(width: 88, alignment: .leading)

          Slider(
            value: Binding(
              get: { currentVolume },
              set: { model.setVolume($0, for: app.bundleID) }
            ),
            in: 0...1
          )
          .accessibilityLabel(L10n.format("%@ volume", app.displayName))

          Text("\(Int((muted ? 0 : currentVolume * 100).rounded()))%")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 34, alignment: .trailing)
        }
        if let error, error != .unsupportedOutputDevice {
          Text(error.message)
            .font(.caption2)
            .foregroundStyle(.red)
        }
      }
    }
  }
#endif
