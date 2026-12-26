import Foundation

/// Turns the 32-bit interface byte counters of two reads into a throughput.
///
/// The counters wrap at 4 GiB and reset when an interface restarts, so the calculator never trusts
/// a single huge jump: a wrap-aware difference above 2 GiB within one tick counts as a reset and
/// contributes nothing, and an interface seen for the first time contributes nothing either.
struct NetworkRateCalculator: Sendable {
  private struct Counters: Sendable {
    var received: UInt32
    var sent: UInt32
  }

  /// A larger wrap-aware difference in one tick is a counter reset, not traffic (2 GiB in one
  /// second is already 17 Gbit/s).
  static let resetThreshold: UInt32 = 1 << 31

  private let maxGap: TimeInterval
  private var previous: [String: Counters] = [:]
  private var previousDate: Date?

  init(maxGap: TimeInterval) {
    self.maxGap = maxGap
  }

  /// `interfaces == nil` means the Mac could not list them.
  mutating func rate(for interfaces: [InterfaceCounters]?, at now: Date) -> MetricReading<
    NetworkRate
  > {
    guard let interfaces else {
      reset()
      return .unavailable
    }
    let current = Dictionary(
      interfaces.filter(InterfaceFilter.isIncluded).map {
        ($0.name, Counters(received: $0.receivedBytes, sent: $0.sentBytes))
      },
      uniquingKeysWith: { first, _ in first })
    defer {
      // Interfaces that went away are forgotten, so they are re-seeded when they come back.
      previous = current
      previousDate = now
    }

    guard let previousDate else { return .seeding }
    let elapsed = now.timeIntervalSince(previousDate)
    guard elapsed > 0, elapsed <= maxGap else { return .seeding }

    var received: UInt64 = 0
    var sent: UInt64 = 0
    for (name, counters) in current {
      guard let before = previous[name] else { continue }
      received += Self.delta(counters.received, since: before.received)
      sent += Self.delta(counters.sent, since: before.sent)
    }
    return .value(
      NetworkRate(
        receivedPerSecond: Double(received) / elapsed,
        sentPerSecond: Double(sent) / elapsed))
  }

  mutating func reset() {
    previous = [:]
    previousDate = nil
  }

  private static func delta(_ current: UInt32, since previous: UInt32) -> UInt64 {
    let difference = current &- previous
    return difference > resetThreshold ? 0 : UInt64(difference)
  }
}
