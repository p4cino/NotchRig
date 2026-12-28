import Foundation

/// A pausable countdown. Pure state: every transition takes the current time.
struct Countdown: Hashable, Codable, Sendable {
  enum Phase: Hashable, Codable, Sendable {
    case running(endsAt: Date)
    case paused(remaining: TimeInterval)
  }

  let duration: TimeInterval
  private(set) var phase: Phase

  init(duration: TimeInterval, startingAt now: Date) {
    self.init(duration: duration, remaining: duration, at: now)
  }

  init(duration: TimeInterval, remaining: TimeInterval, at now: Date) {
    let clampedDuration = max(0, duration)
    let clampedRemaining = min(clampedDuration, max(0, remaining))
    self.duration = clampedDuration
    phase = .running(endsAt: now.addingTimeInterval(clampedRemaining))
  }

  var isPaused: Bool {
    if case .paused = phase { true } else { false }
  }

  func remaining(at now: Date) -> TimeInterval {
    switch phase {
    case .running(let endsAt): max(0, endsAt.timeIntervalSince(now))
    case .paused(let remaining): remaining
    }
  }

  mutating func pause(at now: Date) {
    phase = .paused(remaining: remaining(at: now))
  }

  mutating func resume(at now: Date) {
    guard case .paused(let remaining) = phase else { return }
    phase = .running(endsAt: now.addingTimeInterval(remaining))
  }
}
