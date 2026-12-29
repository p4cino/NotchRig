#if os(macOS)
  import SwiftUI

  struct LANShareSettingsView: View {
    let model: LANShareModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Picker(
          L10n.string("Auto-expire link after"),
          selection: Binding(
            get: { model.preferences.timeoutMinutes },
            set: { model.setTimeoutMinutes($0) }
          )
        ) {
          ForEach(LANSharePreferences.allowedTimeoutOptions, id: \.self) { minutes in
            Text(minutes == 1 ? L10n.string("1 minute") : L10n.format("%lld minutes", minutes))
              .tag(minutes)
          }
        }
        .pickerStyle(.menu)

        Toggle(
          L10n.string("Stop automatically after 1 completed download"),
          isOn: Binding(
            get: { model.preferences.expireAfterSingleDownload },
            set: { model.setExpireAfterSingleDownload($0) }
          )
        )

        Divider()

        Text(
          L10n.string(
            "No server runs until you drop a file. Each share binds only to your local LAN IPv4 interface with an ephemeral port and a 256-bit random token, serves only that single regular file (never symlinks or folders), and shuts down immediately on expiry, Stop, or when the plugin is disabled."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }
#endif
