import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Prevents Mac sleep with timed presets and an active notch indicator.
public final class KeepAwakePlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.keep-awake"),
    name: L10n.string("Keep Awake"),
    shortName: L10n.string("Awake"),
    summary: L10n.string("Prevents Mac sleep with timed presets and an active notch indicator."),
    category: .system,
    systemImage: "cup.and.saucer",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .system
  )

  /// The plugin's Command Palette actions. Voice Capture reaches Keep Awake through these keys, so
  /// renaming one must be a compile error there, not a silent failure.
  public enum CommandKey {
    public static let toggle = "keepawake.toggle"
    public static let stop = "keepawake.stop"
    public static let start15Minutes = "keepawake.start.15m"
    public static let start30Minutes = "keepawake.start.30m"
    public static let start1Hour = "keepawake.start.1h"
    public static let startIndefinitely = "keepawake.start.indefinite"
    /// Offered only while a timed session runs.
    public static let extend15Minutes = "keepawake.extend.15m"
  }

  private(set) var model: KeepAwakeModel?
  private let driver: any SleepAssertionDriver
  private let time: KeepAwakeTimeSource

  #if os(macOS)
    public convenience init() {
      self.init(driver: IOKitSleepAssertionDriver(), time: .system)
    }
  #endif

  init(driver: any SleepAssertionDriver, time: KeepAwakeTimeSource) {
    self.driver = driver
    self.time = time
  }

  public func start(context: PluginContext) {
    model = KeepAwakeModel(context: context, driver: driver, time: time)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(KeepAwakeView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(KeepAwakeSettingsView(model: $0)) }
    }
  #endif
}
