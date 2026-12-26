/// What the System Monitor can measure.
enum MonitorMetric: String, CaseIterable, Hashable, Codable, Sendable {
  case cpu
  case memory
  case gpu
  case network
  case disk

  /// Metrics that have a percentage value an overload alert can watch.
  static let alertable: [MonitorMetric] = [.cpu, .memory, .gpu, .disk]
}
