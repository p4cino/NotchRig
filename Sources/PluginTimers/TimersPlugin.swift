import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Focus timer, Pomodoro and stopwatch. Reference implementation of `NotchPlugin`.
public final class TimersPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.timers"),
    name: L10n.string("Timers"),
    summary: L10n.string("Focus timer, Pomodoro and stopwatch."),
    category: .productivity,
    systemImage: "timer",
    isEnabledByDefault: true,
    permissions: [.notifications]
  )

  /// The plugin's Command Palette actions that other features reach it through. Voice Capture
  /// starts a timer with these two keys and nothing else, so renaming one here must be a compile
  /// error there, not a silent failure.
  public enum CommandKey {
    /// Starts the focus timer at the configured focus length.
    public static let focusStart = "focus.start"
    /// Starts a Pomodoro session.
    public static let pomodoroStart = "pomodoro.start"
  }

  private(set) var model: TimersModel?
  private let time: TimeSource
  private let notifier: any TimerNotifier

  public convenience init() {
    #if os(macOS)
      self.init(time: .system, notifier: MacTimerNotifier())
    #else
      self.init(time: .system, notifier: NoOpTimerNotifier())
    #endif
  }

  init(time: TimeSource, notifier: any TimerNotifier = NoOpTimerNotifier()) {
    self.time = time
    self.notifier = notifier
  }

  public func start(context: PluginContext) {
    model = TimersModel(context: context, time: time, notifier: notifier)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  /// Starts a one-off focus countdown without changing the saved focus length.
  /// Returns `false` when the plugin is not currently active.
  @MainActor
  public func startFocus(durationMinutes: Int) -> Bool {
    guard let model else { return false }
    model.startFocus(durationMinutes: durationMinutes)
    return true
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
