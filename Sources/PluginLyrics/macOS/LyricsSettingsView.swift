#if os(macOS)
  import SwiftUI

  /// Settings rows for the Lyrics plugin inside NotchHub Settings.
  struct LyricsSettingsView: View {
    @Bindable var model: LyricsModel

    var body: some View {
      Toggle("Show live lyrics strip beneath the notch", isOn: $model.preferences.showsLiveStrip)
      Toggle("Show current line as a Live Activity", isOn: $model.preferences.showsLiveActivity)
      Picker("Overlay appearance", selection: $model.preferences.surfaceStyle) {
        Text("Liquid Glass").tag(LyricsSurfaceStyle.liquidGlass)
        Text("Classic Black").tag(LyricsSurfaceStyle.classicBlack)
      }
      HStack(spacing: 12) {
        Button(model.isPopOutOpen ? "Close Lyrics Window" : "Open Lyrics Window") {
          model.togglePopOut()
        }
        Button("Clear Lyrics Cache") {
          model.clearCache()
        }
      }
      if let notice = model.cacheNotice {
        Text(notice)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Text(
        "Active track metadata (title, artist, album, and duration) is sent over HTTPS to the "
          + "public LRCLIB API (lrclib.net) to look up lyrics. No requests are made while Lyrics "
          + "is disabled."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      Text(
        "Found lyrics are cached on this Mac (up to 200 entries, keyed by track title, artist, "
          + "album, and duration) until you clear the cache. The lyrics strip and window are "
          + "hidden from screen capture."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
