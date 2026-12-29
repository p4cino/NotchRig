import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// CPU, memory, GPU, network and disk at a glance, with sparklines while its tab is open and
/// optional overload alerts in the notch.
public final class SystemMonitorPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.system-monitor"),
    name: L10n.string("System Monitor"),
    shortName: L10n.string("System"),
    summary: L10n.string(
      "CPU, memory, GPU, network, disk and thermal pressure, with sparklines and alerts."),
    category: .system,
    systemImage: "cpu",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .system
  )

  private(set) var model: SystemMonitorModel?
  private let provider: any SystemMetricsProvider
  private let clock: MonitorClock
  private let thermalMonitor: any ThermalStateMonitoring

  #if os(macOS)
    public convenience init() {
      self.init(
        provider: MachSystemMetricsProvider(),
        clock: .system(tolerance: { .seconds(min(1, $0 * 0.2)) }),
        thermalMonitor: ProcessInfoThermalStateMonitor())
    }
  #endif

  init(
    provider: any SystemMetricsProvider,
    clock: MonitorClock,
    thermalMonitor: any ThermalStateMonitoring = StaticThermalStateMonitor()
  ) {
    self.provider = provider
    self.clock = clock
    self.thermalMonitor = thermalMonitor
  }

  public func start(context: PluginContext) {
    self.model?.stop()
    let model = SystemMonitorModel(
      context: context,
      provider: provider,
      clock: clock,
      thermalMonitor: thermalMonitor)
    self.model = model
    model.begin()
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(SystemMonitorView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(SystemMonitorSettingsView(model: $0)) }
    }
  #endif
}
