#if os(macOS)
  import SwiftUI

  struct CalendarSettingsView: View {
    @Bindable var model: CalendarModel

    var body: some View {
      Stepper(
        L10n.format("Show meetings %lld min before they start", model.preferences.leadMinutes),
        value: $model.preferences.leadMinutes,
        in: CalendarPreferences.leadMinutesRange
      )
      .onAppear(perform: model.checkAccess)
      if model.access == .granted {
        CalendarToggles(model: model)
      } else {
        CalendarAccessView(model: model)
      }
    }
  }
#endif
