import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// CPU, memory, GPU, network and disk at a glance, with sparklines while its tab is open and
/// optional overload alerts in the notch.
public final class SystemMonitorPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.system-monitor"),
    name: "System Monitor",
    shortName: "System",
    summary: "CPU, memory, GPU, network and disk, with sparklines and overload alerts.",
    category: .system,
    systemImage: "cpu",
    isEnabledByDefault: true,
    permissions: []
  )

  private(set) var model: SystemMonitorModel?
  private let provider: any SystemMetricsProvider
  private let clock: MonitorClock

  #if os(macOS)
    public convenience init() {
      self.init(provider: MachSystemMetricsProvider(), clock: .system)
    }
  #endif

  init(provider: any SystemMetricsProvider, clock: MonitorClock) {
    self.provider = provider
    self.clock = clock
  }

  public func start(context: PluginContext) {
    self.model?.stop()
    let model = SystemMonitorModel(context: context, provider: provider, clock: clock)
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
