import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Prevents Mac sleep with timed presets and an active notch indicator.
public final class KeepAwakePlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.keep-awake"),
    name: "Keep Awake",
    shortName: "Awake",
    summary: "Prevents Mac sleep with timed presets and an active notch indicator.",
    category: .system,
    systemImage: "cup.and.saucer",
    isEnabledByDefault: true,
    permissions: []
  )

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
