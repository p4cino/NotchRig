#if os(macOS)
  import SwiftUI

  struct SpotifySettingsView: View {
    @Bindable var settings: SpotifySettings
    let queue: SpotifyQueueModel?

    var body: some View {
      TextField(text: $settings.clientIDText, prompt: Text(L10n.string("Optional"))) {
        Text(L10n.string("Spotify Client ID"))
        if settings.isClientIDInvalid {
          Text(L10n.string("A Client ID has 32 characters: digits and the letters a to f."))
            .foregroundStyle(.red)
        } else {
          Text(L10n.string("Only needed for Playing Next. Playback controls work without it."))
        }
      }
      .autocorrectionDisabled()

      if let queue {
        LabeledContent(L10n.string("Playing Next")) {
          SpotifyConnectionControls(queue: queue)
        }
        if let notice = queue.notice {
          Text(String(describing: notice))
            .font(.caption)
            .foregroundStyle(.red)
        }
        Text(
          L10n.string(
            "Create an app in the Spotify developer dashboard, add the redirect URI http://127.0.0.1/callback to it and paste its Client ID here. Signing in opens your browser. Notch Hub sends requests to accounts.spotify.com and api.spotify.com only, keeps no client secret, and stores the session in your Keychain."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }

  struct SpotifyConnectionControls: View {
    let queue: SpotifyQueueModel

    var body: some View {
      switch queue.connection {
      case .disconnected:
        Button(L10n.string("Sign in to Spotify")) { queue.connect() }
          .disabled(!queue.canConnect)
      case .connecting:
        HStack {
          ProgressView().controlSize(.small)
          Text(L10n.string("Waiting for your browser…"))
          Button(L10n.string("Cancel")) { queue.cancelConnect() }
        }
      case .connected:
        HStack {
          Text(L10n.string("Signed in"))
          Button(L10n.string("Disconnect")) { queue.disconnect() }
        }
      }
    }
  }

  /// Under the player: what the queue needs from the user, and nothing while all is well.
  struct SpotifyQueueStatusView: View {
    let queue: SpotifyQueueModel

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        switch queue.connection {
        case .disconnected where queue.canConnect:
          HStack(spacing: 8) {
            Text(L10n.string("See what plays next"))
              .foregroundStyle(.secondary)
            Button(L10n.string("Sign in to Spotify")) { queue.connect() }
              .buttonStyle(.notchProminent)
              .controlSize(.small)
          }
        case .connecting:
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(L10n.string("Waiting for your browser…"))
              .foregroundStyle(.secondary)
            Button(L10n.string("Cancel")) { queue.cancelConnect() }
              .controlSize(.small)
          }
        default:
          EmptyView()
        }
        if let notice = queue.notice {
          Text(String(describing: notice))
            .foregroundStyle(.red)
            .lineLimit(2)
        }
      }
      .font(.caption)
    }
  }
#endif
