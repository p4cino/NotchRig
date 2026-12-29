#if os(macOS)
  import SwiftUI

  struct KeepAwakeSettingsView: View {
    @Bindable var model: KeepAwakeModel

    var body: some View {
      Picker(L10n.string("Default preset"), selection: $model.preferences.defaultPreset) {
        ForEach(KeepAwakePreset.allCases) { preset in
          Text(preset.title).tag(preset)
        }
      }
      Picker(L10n.string("Sleep mode"), selection: $model.preferences.mode) {
        ForEach(KeepAwakeMode.allCases) { mode in
          Text(mode.title).tag(mode)
        }
      }
    }
  }
#endif
