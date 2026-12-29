#if os(macOS)
  import SwiftUI

  /// Settings › Plugins › Meeting Status: the one opt-in, and what the plugin does and does not do.
  struct MeetingStatusSettingsView: View {
    let model: MeetingStatusModel

    var body: some View {
      Toggle(
        L10n.string("Keep daily totals after restart"),
        isOn: Binding(
          get: { model.persistsDailyTotals },
          set: { model.setPersistsDailyTotals($0) }
        )
      )
      .accessibilityIdentifier("settings.meetingStatus.persist")
      Text(
        L10n.string(
          "Off by default: minutes are counted in memory and forgotten on quit. On stores one number of minutes per day for the last 7 days, nothing about apps or times."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      Text(
        L10n.string(
          "Call detection reads only whether a microphone or camera is running and which app holds the microphone. It never records audio or video, reads content, or asks for permission."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
