#if os(macOS)
  import Foundation

  /// SCAFFOLD: the module owner implements this with host_processor_info, host_statistics64,
  /// getifaddrs, statfs and IOKit `IOAccelerator` performance statistics.
  @MainActor
  final class MachSystemMetricsProvider: SystemMetricsProvider {
    init() {}

    func read(_ metrics: Set<MonitorMetric>) -> RawSample {
      RawSample()
    }
  }
#endif
