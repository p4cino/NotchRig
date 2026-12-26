#if os(macOS)
  import SwiftUI

  struct YouTubeMusicSettingsView: View {
    @Bindable var settings: YouTubeMusicSettings

    var body: some View {
      Picker("Browser", selection: $settings.values.browserPreference) {
        ForEach(BrowserPreference.allCases) { preference in
          Text(preference.displayName).tag(preference)
        }
      }
      Toggle(isOn: $settings.values.isMiniPlayerEnabled) {
        Text("Show floating mini-player")
        Text("Displays a compact non-activating player near the Dock or screen edge.")
      }
      if settings.values.isMiniPlayerEnabled {
        Picker("Mini-player position", selection: $settings.values.miniPlayerEdge) {
          ForEach(MiniPlayerEdge.allCases) { edge in
            Text(edge.displayName).tag(edge)
          }
        }
      }
      Toggle(isOn: $settings.values.isMediaRemoteFallbackEnabled) {
        Text("Enable MediaRemote adapter fallback")
        Text(
          "Optional external ungive/mediaremote-adapter helper for generic Now Playing sources. Never downloads binaries or links private frameworks."
        )
      }
      if settings.values.isMediaRemoteFallbackEnabled {
        TextField(
          "Adapter script path",
          text: $settings.values.mediaRemoteScriptPath,
          prompt: Text("/path/to/mediaremote-adapter.pl")
        )
        .autocorrectionDisabled()
        TextField(
          "Adapter framework path",
          text: $settings.values.mediaRemoteFrameworkPath,
          prompt: Text("/path/to/MediaRemoteAdapter.framework")
        )
        .autocorrectionDisabled()
        LabeledContent("Adapter status", value: settings.adapterStatus.summary)
      }
    }
  }
#endif
