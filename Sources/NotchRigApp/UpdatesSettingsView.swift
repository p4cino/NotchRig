import NotchCore
import SwiftUI

struct UpdatesSettingsView: View {
  @Bindable var updater: SparkleUpdateController

  var body: some View {
    Form {
      LabeledContent(AppStrings.string("Current version"), value: updater.currentVersionDisplay)

      Picker(
        AppStrings.string("Update channel"),
        selection: Binding(
          get: { updater.preferences.channel },
          set: { updater.setChannel($0) }
        )
      ) {
        ForEach(UpdateChannel.allCases, id: \.self) { channel in
          Text(channel.displayName).tag(channel)
        }
      }
      Text(updater.preferences.channel.summary)
        .font(.caption)
        .foregroundStyle(.secondary)

      Toggle(
        AppStrings.string("Automatically check for updates"),
        isOn: Binding(
          get: { updater.automaticallyChecksForUpdates },
          set: { updater.automaticallyChecksForUpdates = $0 }
        )
      )
      .disabled(!updater.isAvailable)

      Button(AppStrings.string("Check for Updates…"), action: updater.checkForUpdates)
        .disabled(!updater.canCheckForUpdates)

      if let statusMessage = updater.statusMessage {
        Text(statusMessage)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Text(
        AppStrings.string("System profiling is disabled. No hardware or usage telemetry is sent.")
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .formStyle(.grouped)
  }
}
