/// Reads the system. The macOS implementation uses public Mach, BSD and IOKit calls only; tests
/// use a fake. A provider holds no observers, so there is nothing to release.
@MainActor
protocol SystemMetricsProvider: AnyObject {
  /// Reads only the requested metrics, synchronously and quickly (well under a millisecond).
  func read(_ metrics: Set<MonitorMetric>) -> RawSample
}
