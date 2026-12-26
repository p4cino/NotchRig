/// Cumulative CPU ticks summed over all cores. `busy` is user + system + nice.
struct CPUTicks: Hashable, Sendable {
  var busy: UInt64
  var idle: UInt64
}

struct MemoryReading: Hashable, Sendable {
  /// Activity Monitor's "Memory Used": app memory + wired + compressed.
  var usedBytes: UInt64
  var totalBytes: UInt64
}

struct DiskReading: Hashable, Sendable {
  var totalBytes: UInt64
  var availableBytes: UInt64
}

/// The 32-bit byte counters `getifaddrs` reports for one interface.
struct InterfaceCounters: Hashable, Sendable {
  var name: String
  var receivedBytes: UInt32
  var sentBytes: UInt32
  /// IFF_UP and IFF_RUNNING.
  var isRunning: Bool
}

/// What one read of the system returned. A field is `nil` when it was not requested or cannot be
/// read on this Mac (for example the GPU on a machine without `IOAccelerator` statistics).
struct RawSample: Hashable, Sendable {
  var cpu: CPUTicks?
  var memory: MemoryReading?
  /// "Device Utilization %" of the busiest accelerator, 0...100.
  var gpuUtilizationPercent: Double?
  var interfaces: [InterfaceCounters]?
  var disk: DiskReading?

  init(
    cpu: CPUTicks? = nil,
    memory: MemoryReading? = nil,
    gpuUtilizationPercent: Double? = nil,
    interfaces: [InterfaceCounters]? = nil,
    disk: DiskReading? = nil
  ) {
    self.cpu = cpu
    self.memory = memory
    self.gpuUtilizationPercent = gpuUtilizationPercent
    self.interfaces = interfaces
    self.disk = disk
  }
}
