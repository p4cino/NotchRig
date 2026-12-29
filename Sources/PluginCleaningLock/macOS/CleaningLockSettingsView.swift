#if os(macOS)
  import SwiftUI

  struct CleaningLockSettingsView: View {
    @Bindable var model: CleaningLockModel

    var body: some View {
      Stepper(
        value: $model.configuration.autoUnlockSeconds,
        in: CleaningLockConfiguration.autoUnlockRange,
        step: 15
      ) {
        Text(L10n.format("Auto-unlock after %lld seconds", model.configuration.autoUnlockSeconds))
      }
      Text(
        L10n.string(
          "Always unlocks automatically after 30–300 seconds, on 5× Esc within 5 seconds, or if macOS disables input interception, sleeps, or changes displays."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
