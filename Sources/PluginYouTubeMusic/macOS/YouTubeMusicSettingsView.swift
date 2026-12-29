#if os(macOS)
  import SwiftUI

  struct YouTubeMusicSettingsView: View {
    @Bindable var settings: YouTubeMusicSettings

    var body: some View {
      Picker(L10n.string("Browser"), selection: $settings.values.browserPreference) {
        ForEach(BrowserPreference.allCases) { preference in
          Text(preference.displayName).tag(preference)
        }
      }
      Toggle(isOn: $settings.values.isMiniPlayerEnabled) {
        Text(L10n.string("Show floating mini-player"))
        Text(L10n.string("Displays a compact non-activating player near the Dock or screen edge."))
      }
      if settings.values.isMiniPlayerEnabled {
        Picker(L10n.string("Mini-player position"), selection: $settings.values.miniPlayerEdge) {
          ForEach(MiniPlayerEdge.allCases) { edge in
            Text(edge.displayName).tag(edge)
          }
        }
      }
      Toggle(isOn: $settings.values.isMediaRemoteFallbackEnabled) {
        Text(L10n.string("Enable MediaRemote adapter fallback"))
        Text(
          L10n.string(
            "Optional external ungive/mediaremote-adapter helper for generic Now Playing sources. Never downloads binaries or links private frameworks."
          )
        )
      }
      if settings.values.isMediaRemoteFallbackEnabled {
        TextField(
          L10n.string("Adapter script path"),
          text: $settings.values.mediaRemoteScriptPath,
          prompt: Text(L10n.string("/path/to/mediaremote-adapter.pl"))
        )
        .autocorrectionDisabled()
        TextField(
          L10n.string("Adapter framework path"),
          text: $settings.values.mediaRemoteFrameworkPath,
          prompt: Text(L10n.string("/path/to/MediaRemoteAdapter.framework"))
        )
        .autocorrectionDisabled()
        LabeledContent(L10n.string("Adapter status"), value: settings.adapterStatus.summary)
      }
    }
  }
#endif
