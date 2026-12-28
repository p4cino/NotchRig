import Foundation

/// A pausable stopwatch. Pure state: every transition takes the current time.
struct Stopwatch: Hashable, Codable, Sendable {
  enum Phase: Hashable, Codable, Sendable {
    /// `since` is shifted back by earlier laps of running time, so elapsed time is always
    /// `now - since`.
    case running(since: Date)
    case paused(elapsed: TimeInterval)
  }

  private(set) var phase: Phase
  /// Total elapsed time at the end of each lap.
  private(set) var laps: [TimeInterval] = []

  init(startingAt now: Date) {
    phase = .running(since: now)
  }

  var isPaused: Bool {
    if case .paused = phase { true } else { false }
  }

  func elapsed(at now: Date) -> TimeInterval {
    switch phase {
    case .running(let since): max(0, now.timeIntervalSince(since))
    case .paused(let elapsed): elapsed
    }
  }

  mutating func recordLap(at now: Date) {
    laps.append(elapsed(at: now))
  }

  mutating func pause(at now: Date) {
    phase = .paused(elapsed: elapsed(at: now))
  }

  mutating func resume(at now: Date) {
    guard case .paused(let elapsed) = phase else { return }
    phase = .running(since: now.addingTimeInterval(-elapsed))
  }
}
