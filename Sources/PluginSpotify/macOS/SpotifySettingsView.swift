#if os(macOS)
  import SwiftUI

  struct SpotifySettingsView: View {
    @Bindable var settings: SpotifySettings

    var body: some View {
      TextField(text: $settings.clientIDText, prompt: Text("Optional")) {
        Text("Spotify Client ID")
        if settings.isClientIDInvalid {
          Text("A Client ID has 32 characters: digits and the letters a to f.")
            .foregroundStyle(.red)
        } else {
          Text("For the upcoming queue feature. Playback controls work without it.")
        }
      }
      .autocorrectionDisabled()
    }
  }
#endif
