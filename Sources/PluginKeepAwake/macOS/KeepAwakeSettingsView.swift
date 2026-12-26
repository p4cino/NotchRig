#if os(macOS)
  import SwiftUI

  struct KeepAwakeSettingsView: View {
    @Bindable var model: KeepAwakeModel

    var body: some View {
      Picker("Default preset", selection: $model.preferences.defaultPreset) {
        ForEach(KeepAwakePreset.allCases) { preset in
          Text(preset.title).tag(preset)
        }
      }
      Picker("Sleep mode", selection: $model.preferences.mode) {
        ForEach(KeepAwakeMode.allCases) { mode in
          Text(mode.title).tag(mode)
        }
      }
    }
  }
#endif
