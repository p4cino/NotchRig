import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Warns when the charger cannot keep up with the load, and when a USB device links slower
/// than it did before.
public final class HardwareAlertsPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.hardware-alerts"),
    name: L10n.string("Hardware Alerts"),
    shortName: L10n.string("Hardware"),
    summary: L10n.string(
      "Warns about an underpowered charger and USB devices that link slower than before."),
    category: .system,
    systemImage: "cable.connector",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .system
  )

  private(set) var model: HardwareAlertsModel?
  private let source: any HardwareEventSource
  private let clock: AlertClock

  #if os(macOS)
    public convenience init() {
      self.init(source: IOKitHardwareEventSource(), clock: .system)
    }
  #endif

  init(source: any HardwareEventSource, clock: AlertClock) {
    self.source = source
    self.clock = clock
  }

  public func start(context: PluginContext) {
    self.model?.stop()
    let model = HardwareAlertsModel(context: context, source: source, clock: clock)
    self.model = model
    model.begin()
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(HardwareAlertsView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(HardwareAlertsSettingsView(model: $0)) }
    }
  #endif
}
