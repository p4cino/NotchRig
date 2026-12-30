#if os(macOS)
  import SwiftUI

  /// Settings rows for the Lyrics plugin inside NotchRig Settings.
  struct LyricsSettingsView: View {
    @Bindable var model: LyricsModel

    var body: some View {
      Toggle(
        L10n.string("Show live lyrics strip beneath the notch"),
        isOn: $model.preferences.showsLiveStrip)
      Toggle(
        L10n.string("Show current line as a Live Activity"),
        isOn: $model.preferences.showsLiveActivity)
      Picker(L10n.string("Overlay appearance"), selection: $model.preferences.surfaceStyle) {
        Text(L10n.string("Liquid Glass")).tag(LyricsSurfaceStyle.liquidGlass)
        Text(L10n.string("Classic Black")).tag(LyricsSurfaceStyle.classicBlack)
      }
      HStack(spacing: 12) {
        Button(
          model.isPopOutOpen
            ? L10n.string("Close Lyrics Window") : L10n.string("Open Lyrics Window")
        ) {
          model.togglePopOut()
        }
        Button(L10n.string("Clear Lyrics Cache")) {
          model.clearCache()
        }
      }
      if let notice = model.cacheNotice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Text(
        L10n.string(
          "Active track metadata (title, artist, album, and duration) is sent over HTTPS to the public LRCLIB API (lrclib.net) to look up lyrics. No requests are made while Lyrics is disabled."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      Text(
        L10n.string(
          "Found lyrics are cached on this Mac (up to 200 entries, keyed by track title, artist, album, and duration) until you clear the cache. The lyrics strip and window are hidden from screen capture."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
