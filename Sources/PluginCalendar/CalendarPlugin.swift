import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Next meeting with one-click join, and the schedule of the coming week.
public final class CalendarPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.calendar"),
    name: L10n.string("Calendar"),
    summary: L10n.string("Countdown to the next meeting, one-click join and your week."),
    category: .productivity,
    systemImage: "calendar",
    isEnabledByDefault: true,
    permissions: [.calendars]
  )

  private(set) var model: CalendarModel?
  private let source: any CalendarEventSource
  private let environment: CalendarEnvironment

  init(source: any CalendarEventSource, environment: CalendarEnvironment) {
    self.source = source
    self.environment = environment
  }

  public func start(context: PluginContext) {
    model = CalendarModel(context: context, source: source, environment: environment)
  }

  public func stop() {
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(CalendarView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(CalendarSettingsView(model: $0)) }
    }
  #endif
}
