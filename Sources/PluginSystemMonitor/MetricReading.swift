/// One metric's value after deriving it from raw readings.
///
/// The three non-value cases matter to the overload detector: `.seeding` only means "no delta
/// yet" and leaves its state alone, while `.unavailable` means the Mac cannot report the metric.
enum MetricReading<Value: Hashable & Sendable>: Hashable, Sendable {
  case value(Value)
  /// The first sample after a start or a gap: counters need a second reading to become a rate.
  case seeding
  /// The metric cannot be read on this Mac.
  case unavailable
  /// The metric was not part of the latest read.
  case notSampled

  var value: Value? {
    if case .value(let value) = self { value } else { nil }
  }

  func map<Result: Hashable & Sendable>(_ transform: (Value) -> Result) -> MetricReading<Result> {
    switch self {
    case .value(let value): .value(transform(value))
    case .seeding: .seeding
    case .unavailable: .unavailable
    case .notSampled: .notSampled
    }
  }
}

/// Network throughput summed over the physical interfaces, in bytes per second.
struct NetworkRate: Hashable, Sendable {
  var receivedPerSecond: Double
  var sentPerSecond: Double

  var total: Double { receivedPerSecond + sentPerSecond }
}

extension MemoryReading {
  /// 0...100.
  var usedPercent: Double? {
    guard totalBytes > 0 else { return nil }
    return min(100, max(0, Double(usedBytes) / Double(totalBytes) * 100))
  }
}

extension DiskReading {
  var usedBytes: UInt64 { totalBytes >= availableBytes ? totalBytes - availableBytes : 0 }

  /// 0...100.
  var usedPercent: Double? {
    guard totalBytes > 0 else { return nil }
    return min(100, max(0, Double(usedBytes) / Double(totalBytes) * 100))
  }
}

/// Every metric derived from the readings of one tick.
struct MetricSample: Hashable, Sendable {
  var cpu: MetricReading<Double> = .seeding
  var memory: MetricReading<MemoryReading> = .seeding
  var gpu: MetricReading<Double> = .seeding
  var network: MetricReading<NetworkRate> = .seeding
  var disk: MetricReading<DiskReading> = .seeding

  /// The 0...100 value an overload rule watches, or `nil` for a metric without one. The deriver
  /// never reports a memory or disk reading without a total, so `?? 0` is unreachable.
  func percent(for metric: MonitorMetric) -> MetricReading<Double>? {
    switch metric {
    case .cpu: cpu
    case .memory: memory.map { $0.usedPercent ?? 0 }
    case .gpu: gpu
    case .disk: disk.map { $0.usedPercent ?? 0 }
    case .network: nil
    }
  }

  /// Takes every metric `other` actually measured; a `.seeding` result never replaces a value
  /// that is already known.
  mutating func merge(_ other: Self) {
    cpu.merge(other.cpu)
    memory.merge(other.memory)
    gpu.merge(other.gpu)
    network.merge(other.network)
    disk.merge(other.disk)
  }
}

extension MetricReading {
  fileprivate mutating func merge(_ other: Self) {
    switch other {
    case .notSampled:
      break
    case .seeding:
      if value == nil { self = .seeding }
    case .value, .unavailable:
      self = other
    }
  }
}
