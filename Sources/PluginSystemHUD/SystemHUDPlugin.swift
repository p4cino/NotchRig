import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Transient notch HUD overlays for system volume, display brightness and keyboard backlight.
public final class SystemHUDPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.system-hud"),
    name: L10n.string("System HUD"),
    shortName: L10n.string("HUD"),
    summary: L10n.string(
      "Notch HUD overlays for volume, display brightness and keyboard backlight."),
    category: .system,
    systemImage: "slider.horizontal.3",
    isEnabledByDefault: true,
    permissions: [],
    tabGroup: .system
  )

  private(set) var model: SystemHUDModel?
  private let provider: any SystemHUDProvider
  private let time: SystemHUDTimeSource

  #if os(macOS)
    public convenience init() {
      self.init(provider: MacSystemHUDProvider(), time: .system)
    }
  #endif

  init(provider: any SystemHUDProvider, time: SystemHUDTimeSource) {
    self.provider = provider
    self.time = time
  }

  public func start(context: PluginContext) {
    model = SystemHUDModel(context: context, provider: provider, time: time)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(SystemHUDView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(SystemHUDSettingsView(model: $0)) }
    }
  #endif
}
