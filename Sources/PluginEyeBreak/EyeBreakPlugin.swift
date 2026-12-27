import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// 20-20-20 eye-break reminders paired with a lightweight daily active Screen Time summary.
public final class EyeBreakPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.eye-break"),
    name: "Eye Break",
    shortName: "Eye Break",
    summary: "20-20-20 eye-break reminders and a lightweight daily active Screen Time summary.",
    category: .system,
    systemImage: "eye",
    isEnabledByDefault: true,
    permissions: []
  )

  private(set) var model: EyeBreakModel?
  private let observer: any EyeBreakActivityObserver
  private let clock: EyeBreakClock

  #if os(macOS)
    public convenience init() {
      self.init(observer: SystemEyeBreakActivityObserver(), clock: .system)
    }
  #endif

  init(observer: any EyeBreakActivityObserver, clock: EyeBreakClock) {
    self.observer = observer
    self.clock = clock
  }

  public func start(context: PluginContext) {
    model = EyeBreakModel(context: context, observer: observer, clock: clock)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(EyeBreakView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(EyeBreakSettingsView(model: $0)) }
    }
  #endif
}
