import Foundation
import NotchTestSupport
import Testing

@testable import PluginSystemMonitor

struct SampleDeriverTests {
  private let start = Date(timeIntervalSinceReferenceDate: 0)

  private func at(_ seconds: TimeInterval) -> Date { start + seconds }

  private func cpu(busy: UInt64, idle: UInt64) -> RawSample {
    RawSample(cpu: CPUTicks(busy: busy, idle: idle))
  }

  // MARK: CPU

  @Test func firstCPUSampleIsSeeding() {
    var deriver = SampleDeriver()
    let sample = deriver.derive(cpu(busy: 100, idle: 100), requested: [.cpu], at: at(0))
    #expect(sample.cpu == .seeding)
  }

  @Test func cpuUtilizationIsTheBusyShareOfTheDelta() {
    var deriver = SampleDeriver()
    _ = deriver.derive(cpu(busy: 100, idle: 100), requested: [.cpu], at: at(0))
    let sample = deriver.derive(cpu(busy: 175, idle: 125), requested: [.cpu], at: at(1))
    #expect(sample.cpu == .value(75))
  }

  @Test func cpuIsClampedAndIdleSystemReadsZero() {
    var deriver = SampleDeriver()
    _ = deriver.derive(cpu(busy: 0, idle: 0), requested: [.cpu], at: at(0))
    #expect(
      deriver.derive(cpu(busy: 0, idle: 500), requested: [.cpu], at: at(1)).cpu == .value(0))
    #expect(
      deriver.derive(cpu(busy: 500, idle: 500), requested: [.cpu], at: at(2)).cpu == .value(100))
  }

  @Test func cpuGapReseedsInsteadOfReportingAnAverage() {
    var deriver = SampleDeriver(maxGap: 15)
    _ = deriver.derive(cpu(busy: 0, idle: 0), requested: [.cpu], at: at(0))
    // The Mac slept for a minute: the delta would span the sleep.
    #expect(
      deriver.derive(cpu(busy: 10, idle: 990), requested: [.cpu], at: at(60)).cpu == .seeding)
    #expect(
      deriver.derive(cpu(busy: 60, idle: 1_040), requested: [.cpu], at: at(61)).cpu == .value(50))
  }

  @Test func cpuClockGoingBackwardsReseeds() {
    var deriver = SampleDeriver()
    _ = deriver.derive(cpu(busy: 0, idle: 0), requested: [.cpu], at: at(10))
    #expect(deriver.derive(cpu(busy: 50, idle: 50), requested: [.cpu], at: at(5)).cpu == .seeding)
    #expect(
      deriver.derive(cpu(busy: 100, idle: 100), requested: [.cpu], at: at(6)).cpu == .value(50))
  }

  @Test func cpuCounterGoingBackwardsReseeds() {
    var deriver = SampleDeriver()
    _ = deriver.derive(cpu(busy: 1_000, idle: 1_000), requested: [.cpu], at: at(0))
    #expect(deriver.derive(cpu(busy: 10, idle: 10), requested: [.cpu], at: at(1)).cpu == .seeding)
  }

  @Test func cpuWithoutElapsedTicksKeepsTheOlderReading() {
    var deriver = SampleDeriver()
    _ = deriver.derive(cpu(busy: 100, idle: 100), requested: [.cpu], at: at(0))
    #expect(
      deriver.derive(cpu(busy: 100, idle: 100), requested: [.cpu], at: at(1)).cpu == .seeding)
    #expect(
      deriver.derive(cpu(busy: 150, idle: 150), requested: [.cpu], at: at(2)).cpu == .value(50))
  }

  @Test func missingCPUReadingIsUnavailableAndSeedsAgain() {
    var deriver = SampleDeriver()
    _ = deriver.derive(cpu(busy: 0, idle: 0), requested: [.cpu], at: at(0))
    #expect(deriver.derive(RawSample(), requested: [.cpu], at: at(1)).cpu == .unavailable)
    #expect(deriver.derive(cpu(busy: 50, idle: 50), requested: [.cpu], at: at(2)).cpu == .seeding)
  }

  // MARK: Instantaneous metrics

  @Test func unrequestedMetricsAreNotSampled() {
    var deriver = SampleDeriver()
    let raw = RawSample(
      cpu: CPUTicks(busy: 1, idle: 1), memory: MemoryReading(usedBytes: 1, totalBytes: 2))
    let sample = deriver.derive(raw, requested: [.memory], at: at(0))
    #expect(sample.cpu == .notSampled)
    #expect(sample.gpu == .notSampled)
    #expect(sample.network == .notSampled)
    #expect(sample.disk == .notSampled)
    #expect(sample.memory == .value(MemoryReading(usedBytes: 1, totalBytes: 2)))
  }

  @Test func memoryAndDiskPercentages() {
    var deriver = SampleDeriver()
    let raw = RawSample(
      memory: MemoryReading(usedBytes: 25, totalBytes: 100),
      disk: DiskReading(totalBytes: 200, availableBytes: 50))
    let sample = deriver.derive(raw, requested: [.memory, .disk], at: at(0))
    #expect(sample.percent(for: .memory) == .value(25))
    #expect(sample.percent(for: .disk) == .value(75))
    #expect(sample.disk.value?.usedBytes == 150)
  }

  @Test func zeroTotalsAreUnavailable() {
    var deriver = SampleDeriver()
    let raw = RawSample(
      memory: MemoryReading(usedBytes: 0, totalBytes: 0),
      disk: DiskReading(totalBytes: 0, availableBytes: 0))
    let sample = deriver.derive(raw, requested: [.memory, .disk], at: at(0))
    #expect(sample.memory == .unavailable)
    #expect(sample.disk == .unavailable)
  }

  @Test func availableSpaceAboveTheTotalReadsAsEmpty() {
    let disk = DiskReading(totalBytes: 100, availableBytes: 120)
    #expect(disk.usedBytes == 0)
    #expect(disk.usedPercent == 0)
  }

  @Test func gpuIsClampedAndMissingMeansUnavailable() {
    var deriver = SampleDeriver()
    func gpu(_ percent: Double?) -> MetricReading<Double> {
      deriver.derive(RawSample(gpuUtilizationPercent: percent), requested: [.gpu], at: at(0)).gpu
    }
    #expect(gpu(42) == .value(42))
    #expect(gpu(140) == .value(100))
    #expect(gpu(-3) == .value(0))
    #expect(gpu(nil) == .unavailable)
    #expect(gpu(.nan) == .unavailable)
  }

  @Test func networkHasNoPercentage() {
    #expect(MetricSample().percent(for: .network) == nil)
  }

  // MARK: Merging

  @Test func mergeTakesMeasuredMetricsAndKeepsKnownValuesAcrossSeeding() {
    var shown = MetricSample(cpu: .value(30), gpu: .value(10))
    shown.merge(
      MetricSample(
        cpu: .seeding, memory: .value(MemoryReading(usedBytes: 1, totalBytes: 2)),
        gpu: .unavailable, network: .notSampled, disk: .notSampled))
    #expect(shown.cpu == .value(30))
    #expect(shown.memory == .value(MemoryReading(usedBytes: 1, totalBytes: 2)))
    #expect(shown.gpu == .unavailable)
    #expect(shown.network == .seeding)
  }
}

struct NetworkRateCalculatorTests {
  private let start = Date(timeIntervalSinceReferenceDate: 0)

  private func rate(
    _ calculator: inout NetworkRateCalculator, _ interfaces: [InterfaceCounters]?,
    at seconds: TimeInterval
  ) -> MetricReading<NetworkRate> {
    calculator.rate(for: interfaces, at: start + seconds)
  }

  @Test func firstReadSeedsThenReportsBytesPerSecond() {
    var calculator = NetworkRateCalculator(maxGap: 15)
    #expect(
      rate(&calculator, [.stub(received: 1_000, sent: 500)], at: 0) == .seeding)
    #expect(
      rate(&calculator, [.stub(received: 3_000, sent: 700)], at: 2)
        == .value(NetworkRate(receivedPerSecond: 1_000, sentPerSecond: 100)))
  }

  @Test func sumsOnlyPhysicalRunningInterfaces() {
    var calculator = NetworkRateCalculator(maxGap: 15)
    let before = [
      InterfaceCounters.stub("en0", received: 0, sent: 0),
      .stub("lo0", received: 0, sent: 0),
      .stub("utun3", received: 0, sent: 0),
      .stub("awdl0", received: 0, sent: 0),
      .stub("bridge0", received: 0, sent: 0),
      .stub("en5", received: 0, sent: 0, isRunning: false),
      .stub("en1", received: 0, sent: 0),
    ]
    let after = [
      InterfaceCounters.stub("en0", received: 100, sent: 10),
      .stub("lo0", received: 999_999, sent: 999_999),
      .stub("utun3", received: 999_999, sent: 999_999),
      .stub("awdl0", received: 999_999, sent: 999_999),
      .stub("bridge0", received: 999_999, sent: 999_999),
      .stub("en5", received: 999_999, sent: 999_999, isRunning: false),
      .stub("en1", received: 50, sent: 5),
    ]
    _ = rate(&calculator, before, at: 0)
    #expect(
      rate(&calculator, after, at: 1)
        == .value(NetworkRate(receivedPerSecond: 150, sentPerSecond: 15)))
  }

  @Test func aCounterWrapIsNotAReset() {
    var calculator = NetworkRateCalculator(maxGap: 15)
    _ = rate(&calculator, [.stub(received: UInt32.max - 99, sent: 0)], at: 0)
    #expect(
      rate(&calculator, [.stub(received: 100, sent: 0)], at: 1)
        == .value(NetworkRate(receivedPerSecond: 200, sentPerSecond: 0)))
  }

  @Test func aCounterResetContributesNothingInsteadOfASpike() {
    var calculator = NetworkRateCalculator(maxGap: 15)
    _ = rate(&calculator, [.stub(received: 1_000_000_000, sent: 1_500_000_000)], at: 0)
    #expect(
      rate(&calculator, [.stub(received: 1_000, sent: 500)], at: 1)
        == .value(NetworkRate(receivedPerSecond: 0, sentPerSecond: 0)))
    // The new counters are the baseline from here on.
    #expect(
      rate(&calculator, [.stub(received: 3_000, sent: 600)], at: 2)
        == .value(NetworkRate(receivedPerSecond: 2_000, sentPerSecond: 100)))
  }

  @Test func aNewInterfaceIsSeededAndAnInterfaceThatLeftIsForgotten() {
    var calculator = NetworkRateCalculator(maxGap: 15)
    _ = rate(&calculator, [.stub("en0", received: 0)], at: 0)
    // en1 shows up with a large counter: it must not count as traffic.
    #expect(
      rate(&calculator, [.stub("en0", received: 100), .stub("en1", received: 9_000_000)], at: 1)
        == .value(NetworkRate(receivedPerSecond: 100, sentPerSecond: 0)))
    // en1 goes away and returns with a different counter: seeded again.
    _ = rate(&calculator, [.stub("en0", received: 200)], at: 2)
    #expect(
      rate(&calculator, [.stub("en0", received: 300), .stub("en1", received: 5)], at: 3)
        == .value(NetworkRate(receivedPerSecond: 100, sentPerSecond: 0)))
  }

  @Test func aGapSeedsAgain() {
    var calculator = NetworkRateCalculator(maxGap: 15)
    _ = rate(&calculator, [.stub(received: 0)], at: 0)
    #expect(rate(&calculator, [.stub(received: 9_000)], at: 600) == .seeding)
    #expect(
      rate(&calculator, [.stub(received: 9_100)], at: 601)
        == .value(NetworkRate(receivedPerSecond: 100, sentPerSecond: 0)))
  }

  @Test func noInterfacesMeansZeroTrafficNotUnavailable() {
    var calculator = NetworkRateCalculator(maxGap: 15)
    _ = rate(&calculator, [], at: 0)
    #expect(
      rate(&calculator, [], at: 1) == .value(NetworkRate(receivedPerSecond: 0, sentPerSecond: 0)))
  }

  @Test func anUnreadableInterfaceListIsUnavailableAndSeedsAgain() {
    var calculator = NetworkRateCalculator(maxGap: 15)
    _ = rate(&calculator, [.stub(received: 0)], at: 0)
    #expect(rate(&calculator, nil, at: 1) == .unavailable)
    #expect(rate(&calculator, [.stub(received: 500)], at: 2) == .seeding)
  }
}

struct InterfaceFilterTests {
  @Test(arguments: [
    ("en0", true, true),
    ("en12", true, true),
    ("en0", false, false),
    ("lo0", true, false),
    ("utun2", true, false),
    ("awdl0", true, false),
    ("bridge0", true, false),
    ("llw0", true, false),
    ("anpi0", true, false),
    ("gif0", false, false),
  ])
  func includesOnlyRunningPhysicalInterfaces(name: String, isRunning: Bool, expected: Bool) {
    #expect(InterfaceFilter.isIncluded(.stub(name, isRunning: isRunning)) == expected)
  }
}
