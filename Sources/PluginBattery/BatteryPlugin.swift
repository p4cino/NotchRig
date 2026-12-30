import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Displays live battery percentage, charging status, low-power mode and time remaining.
public final class BatteryPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.battery"),
    name: L10n.string("Battery"),
    shortName: L10n.string("Battery"),
    summary: L10n.string(
      "Live battery percentage, charging status, low-power mode and time remaining."),
    category: .system,
    systemImage: "battery.100percent",
    isEnabledByDefault: true,
    permissions: [],
    tabGroup: .system
  )

  private(set) var model: BatteryModel?
  private let provider: any BatteryProvider

  #if os(macOS)
    public convenience init() {
      self.init(provider: IOKitBatteryProvider())
    }
  #endif

  init(provider: any BatteryProvider) {
    self.provider = provider
  }

  public func start(context: PluginContext) {
    model = BatteryModel(context: context, provider: provider)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(BatteryView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(BatterySettingsView(model: $0)) }
    }
  #endif
}
