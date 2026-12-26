import Foundation

/// A pausable countdown. Pure state: every transition takes the current time.
struct Countdown: Hashable, Sendable {
  enum Phase: Hashable, Sendable {
    case running(endsAt: Date)
    case paused(remaining: TimeInterval)
  }

  let duration: TimeInterval
  private(set) var phase: Phase

  init(duration: TimeInterval, startingAt now: Date) {
    let clamped = max(0, duration)
    self.duration = clamped
    phase = .running(endsAt: now.addingTimeInterval(clamped))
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
