import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Focus timer, Pomodoro and stopwatch. Reference implementation of `NotchPlugin`.
public final class TimersPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.timers"),
    name: "Timers",
    summary: "Focus timer, Pomodoro and stopwatch.",
    category: .productivity,
    systemImage: "timer"
  )

  private(set) var model: TimersModel?
  private let time: TimeSource

  public convenience init() {
    self.init(time: .system)
  }

  init(time: TimeSource) {
    self.time = time
  }

  public func start(context: PluginContext) {
    model = TimersModel(context: context, time: time)
  }

  public func stop() {
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(TimersView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(TimersSettingsView(model: $0)) }
    }
  #endif
}
