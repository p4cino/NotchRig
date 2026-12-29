import Foundation
import NotchTestSupport

@testable import PluginSystemMonitor

/// Manually advanced clock for the sampling loop: sleeping tasks wake only when the test says so.
@MainActor
final class ManualMonitorClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now = Date(timeIntervalSinceReferenceDate: 1_000)
  private var sleepers: [UUID: Sleeper] = [:]

  /// Number of tasks currently waiting on the clock.
  var sleeperCount: Int { sleepers.count }

  var clock: MonitorClock {
    MonitorClock(now: { self.now }, sleep: { try await self.sleep($0) })
  }

  /// Moves time forward in `step` increments, letting the loop run between them, as a real
  /// clock would. A single large `advance` models the Mac sleeping.
  func run(for duration: TimeInterval, step: TimeInterval = 1) async {
    var remaining = duration
    while remaining > 0 {
      let next = min(step, remaining)
      await advance(by: next)
      remaining -= next
    }
  }

  func advance(by interval: TimeInterval) async {
    await settle()
    now += interval
    for (id, sleeper) in sleepers where sleeper.deadline <= now {
      sleepers[id] = nil
      sleeper.continuation.resume()
    }
    await settle()
  }

  private func sleep(_ interval: TimeInterval) async throws {
    let id = UUID()
    let deadline = now + interval
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation {
        sleepers[id] = Sleeper(deadline: deadline, continuation: $0)
      }
    } onCancel: {
      Task { @MainActor in
        self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
      }
    }
  }
}

/// A provider whose readings the test scripts. Counters advance by a fixed amount per read, so
/// the derived percentages equal the scripted ones whatever the clock says.
@MainActor
final class FakeMetricsProvider: SystemMetricsProvider {
  static let totalBytes: UInt64 = 1_000

  var cpuPercent: Double? = 10
  var memoryPercent: Double? = 40
  var gpuPercent: Double? = 5
  var diskPercent: Double? = 50
  var interfaces: [InterfaceCounters]? = []

  /// The metrics requested by every read, in order.
  private(set) var requests: [Set<MonitorMetric>] = []
  private var busyTicks: UInt64 = 0
  private var idleTicks: UInt64 = 0

  var readCount: Int { requests.count }

  func read(_ metrics: Set<MonitorMetric>) -> RawSample {
    requests.append(metrics)
    var sample = RawSample()
    if metrics.contains(.cpu), let cpuPercent {
      let busy = UInt64(cpuPercent * 10)
      busyTicks += busy
      idleTicks += 1_000 - busy
      sample.cpu = CPUTicks(busy: busyTicks, idle: idleTicks)
    }
    if metrics.contains(.memory), let memoryPercent {
      sample.memory = MemoryReading(
        usedBytes: UInt64(memoryPercent * 10), totalBytes: Self.totalBytes)
    }
    if metrics.contains(.gpu) {
      sample.gpuUtilizationPercent = gpuPercent
    }
    if metrics.contains(.network) {
      sample.interfaces = interfaces
    }
    if metrics.contains(.disk), let diskPercent {
      sample.disk = DiskReading(
        totalBytes: Self.totalBytes, availableBytes: UInt64((100 - diskPercent) * 10))
    }
    return sample
  }
}

extension InterfaceCounters {
  static func stub(
    _ name: String = "en0", received: UInt32 = 0, sent: UInt32 = 0, isRunning: Bool = true
  ) -> Self {
    Self(name: name, receivedBytes: received, sentBytes: sent, isRunning: isRunning)
  }
}

/// Manually driven thermal pressure monitor for unit tests.
@MainActor
final class FakeThermalStateMonitor: ThermalStateMonitoring {
  var currentState: ThermalState
  private(set) var startCount = 0
  private(set) var stopCount = 0
  private(set) var isObserving = false
  private var onChange: (@MainActor @Sendable (ThermalState) -> Void)?
  private var lastOnChange: (@MainActor @Sendable (ThermalState) -> Void)?

  init(initialState: ThermalState = .nominal) {
    currentState = initialState
  }

  func start(onChange: @escaping @MainActor @Sendable (ThermalState) -> Void) {
    startCount += 1
    isObserving = true
    self.onChange = onChange
    lastOnChange = onChange
  }

  func stop() {
    stopCount += 1
    isObserving = false
    onChange = nil
  }

  func emit(_ state: ThermalState) {
    currentState = state
    guard isObserving else { return }
    onChange?(state)
  }

  /// Invokes the last registered handler directly even after `stop()`, verifying model guards.
  func emitLate(_ state: ThermalState) {
    currentState = state
    lastOnChange?(state)
  }
}
