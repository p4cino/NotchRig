import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Breaks: 20-20-20 eye-break reminders with a lightweight daily active Screen Time summary, and
/// movement reminders (stand up, stretch, walk, drink water). Both pause on the same conditions.
public final class EyeBreakPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.eye-break"),
    name: L10n.string("Breaks"),
    shortName: L10n.string("Breaks"),
    summary: L10n.string(
      "20-20-20 eye-break reminders, movement reminders and a lightweight daily active Screen Time summary."
    ),
    category: .system,
    systemImage: "eye",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .system
  )

  private(set) var model: EyeBreakModel?
  private(set) var movementModel: MovementModel?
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
    let registry = BreakCommandRegistry(context: context)
    let eye = EyeBreakModel(
      context: context, observer: observer, clock: clock, commandSink: registry.eyeSink)
    let movement = MovementModel(
      context: context, clock: clock, environment: eye.environment,
      commandSink: registry.movementSink)
    // One observer feeds both: Eye Break forwards every event, so movement reminders pause on the
    // very same lock, sleep and call conditions.
    eye.environmentSink = { [weak movement] event in movement?.handleEnvironmentEvent(event) }
    model = eye
    movementModel = movement
  }

  public func stop() {
    model?.stop()
    movementModel?.stop()
    model = nil
    movementModel = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      guard let model, let movementModel else { return nil }
      return AnyView(BreaksView(eye: model, movement: movementModel))
    }

    public func makeSettingsView() -> AnyView? {
      guard let model, let movementModel else { return nil }
      return AnyView(BreaksSettingsView(eye: model, movement: movementModel))
    }
  #endif
}
