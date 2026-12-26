#if os(macOS)
  import Darwin
  import Foundation
  import IOKit

  /// Reads the system with public APIs only: Mach host statistics, `getifaddrs`, `statfs` and the
  /// `IOAccelerator` performance statistics in the IORegistry. None of them needs a privacy
  /// permission, a helper or elevated rights, and each read costs a few microseconds.
  @MainActor
  final class MachSystemMetricsProvider: SystemMetricsProvider {
    init() {}

    func read(_ metrics: Set<MonitorMetric>) -> RawSample {
      RawSample(
        cpu: metrics.contains(.cpu) ? Self.readCPU() : nil,
        memory: metrics.contains(.memory) ? Self.readMemory() : nil,
        gpuUtilizationPercent: metrics.contains(.gpu) ? Self.readGPU() : nil,
        interfaces: metrics.contains(.network) ? Self.readInterfaces() : nil,
        disk: metrics.contains(.disk) ? Self.readDisk() : nil
      )
    }

    /// The host port, fetched once: every `mach_host_self()` call adds a send-right reference.
    private static let host = mach_host_self()

    // MARK: CPU

    private static func readCPU() -> CPUTicks? {
      var processorCount: natural_t = 0
      var info: processor_info_array_t?
      var infoCount: mach_msg_type_number_t = 0
      let result = host_processor_info(
        Self.host, PROCESSOR_CPU_LOAD_INFO, &processorCount, &info, &infoCount)
      guard result == KERN_SUCCESS, let info else { return nil }
      defer {
        // The kernel allocated the array in this task's address space.
        _ = vm_deallocate(
          mach_task_self_, vm_address_t(bitPattern: info),
          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
      }

      let stride = Int(CPU_STATE_MAX)
      guard Int(infoCount) >= Int(processorCount) * stride else { return nil }
      var busy: UInt64 = 0
      var idle: UInt64 = 0
      for core in 0..<Int(processorCount) {
        let base = core * stride
        // The tick counters are unsigned values delivered in a signed type.
        func ticks(_ state: Int32) -> UInt64 {
          UInt64(UInt32(bitPattern: info[base + Int(state)]))
        }
        busy += ticks(CPU_STATE_USER) + ticks(CPU_STATE_SYSTEM) + ticks(CPU_STATE_NICE)
        idle += ticks(CPU_STATE_IDLE)
      }
      return CPUTicks(busy: busy, idle: idle)
    }

    // MARK: Memory

    private static func readMemory() -> MemoryReading? {
      var statistics = vm_statistics64_data_t()
      var count = mach_msg_type_number_t(
        MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
      let result = withUnsafeMutablePointer(to: &statistics) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          host_statistics64(Self.host, HOST_VM_INFO64, $0, &count)
        }
      }
      guard result == KERN_SUCCESS else { return nil }

      // Activity Monitor's "Memory Used": app memory (anonymous pages minus purgeable ones) plus
      // wired plus compressed memory.
      let pages =
        UInt64(statistics.internal_page_count) &- UInt64(statistics.purgeable_count)
        &+ UInt64(statistics.wire_count) &+ UInt64(statistics.compressor_page_count)
      let pageSize = UInt64(getpagesize())
      let total = ProcessInfo.processInfo.physicalMemory
      return MemoryReading(usedBytes: min(pages &* pageSize, total), totalBytes: total)
    }

    // MARK: GPU

    /// The busiest accelerator's "Device Utilization %", or `nil` when the Mac does not publish it.
    private static func readGPU() -> Double? {
      var iterator = io_iterator_t()
      guard
        IOServiceGetMatchingServices(
          kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
      else { return nil }
      defer { IOObjectRelease(iterator) }

      var busiest: Double?
      while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
        defer { IOObjectRelease(service) }
        guard
          let statistics = IORegistryEntryCreateCFProperty(
            service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
          )?.takeRetainedValue() as? [String: Any],
          let utilization = statistics["Device Utilization %"] as? NSNumber
        else { continue }
        busiest = max(busiest ?? 0, utilization.doubleValue)
      }
      return busiest
    }

    // MARK: Network

    private static func readInterfaces() -> [InterfaceCounters]? {
      var list: UnsafeMutablePointer<ifaddrs>?
      guard getifaddrs(&list) == 0, let first = list else { return nil }
      defer { freeifaddrs(list) }

      var interfaces: [InterfaceCounters] = []
      for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let interface = entry.pointee
        // The link-layer entry of an interface is the one that carries its byte counters.
        guard let address = interface.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
          let data = interface.ifa_data
        else { continue }
        let counters = data.assumingMemoryBound(to: if_data.self).pointee
        let flags = Int32(bitPattern: interface.ifa_flags)
        interfaces.append(
          InterfaceCounters(
            name: String(cString: interface.ifa_name),
            receivedBytes: counters.ifi_ibytes,
            sentBytes: counters.ifi_obytes,
            isRunning: flags & IFF_UP != 0 && flags & IFF_RUNNING != 0))
      }
      return interfaces
    }

    // MARK: Disk

    /// The data volume: on a Mac with a sealed system volume, `/` is a read-only snapshot.
    private static func readDisk() -> DiskReading? {
      for path in ["/System/Volumes/Data", "/"] {
        var stats = statfs()
        guard statfs(path, &stats) == 0, stats.f_blocks > 0 else { continue }
        let blockSize = UInt64(stats.f_bsize)
        return DiskReading(
          totalBytes: UInt64(stats.f_blocks) &* blockSize,
          availableBytes: UInt64(stats.f_bavail) &* blockSize)
      }
      return nil
    }
  }
#endif
