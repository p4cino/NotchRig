import Foundation

/// Derives percentages and rates from raw readings.
///
/// It owns the previous reading of every counter-based metric and outlives sampling-plan changes:
/// switching between the 1 s and 5 s loop keeps the deltas valid (the gap stays below `maxGap`).
struct SampleDeriver: Sendable {
  private let maxGap: TimeInterval
  private var previousCPU: (ticks: CPUTicks, date: Date)?
  private var network: NetworkRateCalculator

  init(maxGap: TimeInterval = SamplingPolicy.maxSampleGap) {
    self.maxGap = maxGap
    network = NetworkRateCalculator(maxGap: maxGap)
  }

  /// Metrics outside `requested` come back as `.notSampled`.
  mutating func derive(
    _ raw: RawSample, requested: Set<MonitorMetric>, at now: Date
  ) -> MetricSample {
    var sample = MetricSample(
      cpu: .notSampled, memory: .notSampled, gpu: .notSampled, network: .notSampled,
      disk: .notSampled)
    if requested.contains(.cpu) {
      sample.cpu = cpuUtilization(raw.cpu, at: now)
    }
    if requested.contains(.memory) {
      sample.memory = Self.capacity(raw.memory, total: \.totalBytes)
    }
    if requested.contains(.gpu) {
      sample.gpu =
        raw.gpuUtilizationPercent.flatMap { $0.isFinite ? $0 : nil }
        .map { .value(min(100, max(0, $0))) } ?? .unavailable
    }
    if requested.contains(.network) {
      sample.network = network.rate(for: raw.interfaces, at: now)
    }
    if requested.contains(.disk) {
      sample.disk = Self.capacity(raw.disk, total: \.totalBytes)
    }
    return sample
  }

  private mutating func cpuUtilization(_ ticks: CPUTicks?, at now: Date) -> MetricReading<Double> {
    guard let ticks else {
      previousCPU = nil
      return .unavailable
    }
    guard let previous = previousCPU else {
      previousCPU = (ticks, now)
      return .seeding
    }
    let elapsed = now.timeIntervalSince(previous.date)
    // The same instant twice: nothing new to learn.
    guard elapsed != 0 else { return .seeding }
    guard elapsed > 0, elapsed <= maxGap, ticks.busy >= previous.ticks.busy,
      ticks.idle >= previous.ticks.idle
    else {
      previousCPU = (ticks, now)
      return .seeding
    }
    let busy = ticks.busy - previous.ticks.busy
    let total = busy + (ticks.idle - previous.ticks.idle)
    // No tick elapsed yet: keep the older reading so the next delta is larger.
    guard total > 0 else { return .seeding }
    previousCPU = (ticks, now)
    return .value(min(100, max(0, Double(busy) / Double(total) * 100)))
  }

  private static func capacity<Reading: Hashable & Sendable>(
    _ reading: Reading?, total: KeyPath<Reading, UInt64>
  ) -> MetricReading<Reading> {
    guard let reading, reading[keyPath: total] > 0 else { return .unavailable }
    return .value(reading)
  }
}
