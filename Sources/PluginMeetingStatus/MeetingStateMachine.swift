import Foundation

/// Turns the raw "something uses the microphone or camera" signal into a call that starts and ends.
///
/// Two debounces keep the notch calm. A short blip (a notification sound, a dictation click) never
/// becomes a call, and a short gap in the middle of one (switching headphones, a join that
/// re-opens the device) does not end it. Pure value type with no clock: the caller passes the
/// time and arms one timer for `deadline` only while one is pending.
struct MeetingStateMachine: Equatable, Sendable {
  struct Timing: Equatable, Sendable {
    /// How long the signal must hold before it counts as a call.
    var startDelay: TimeInterval = 3
    /// How long the signal may stay off before the call is over.
    var endGrace: TimeInterval = 8
  }

  enum Phase: Equatable, Sendable {
    case idle
    /// Active, but not for long enough to be a call yet.
    case starting(since: Date)
    case inCall(since: Date)
    /// The signal went off at `lastActive`; the call ends if it stays off for the grace period.
    case ending(since: Date, lastActive: Date)
  }

  enum Transition: Equatable, Sendable {
    /// A call is confirmed. `since` is when the signal first appeared, not when it was confirmed.
    case callStarted(since: Date)
    /// The call is over. It lasted from `start` to `end`, the moment the signal went off.
    case callEnded(start: Date, end: Date)
  }

  let timing: Timing
  private(set) var phase: Phase = .idle

  init(timing: Timing = Timing()) {
    self.timing = timing
  }

  var isInCall: Bool {
    switch phase {
    case .inCall, .ending: true
    case .idle, .starting: false
    }
  }

  /// When the call began, while there is one.
  var callStart: Date? {
    switch phase {
    case .inCall(let since), .ending(let since, _): since
    case .idle, .starting: nil
    }
  }

  /// When `settle(at:)` must be called next, or `nil` when nothing is pending.
  var deadline: Date? {
    switch phase {
    case .idle, .inCall: nil
    case .starting(let since): since.addingTimeInterval(timing.startDelay)
    case .ending(_, let lastActive): lastActive.addingTimeInterval(timing.endGrace)
    }
  }

  /// Feeds the current signal. Settles anything that came due first, so a late timer is harmless.
  mutating func update(isActive: Bool, at now: Date) -> [Transition] {
    var transitions = settle(at: now)
    switch (phase, isActive) {
    case (.idle, true):
      phase = .starting(since: now)
      transitions += settle(at: now)
    case (.starting, false):
      phase = .idle
    case (.inCall(let since), false):
      phase = .ending(since: since, lastActive: now)
      transitions += settle(at: now)
    case (.ending(let since, _), true):
      phase = .inCall(since: since)
    case (.idle, false), (.starting, true), (.inCall, true), (.ending, false):
      break
    }
    return transitions
  }

  /// Applies a debounce that has expired by `now`.
  mutating func settle(at now: Date) -> [Transition] {
    switch phase {
    case .starting(let since) where now >= since.addingTimeInterval(timing.startDelay):
      phase = .inCall(since: since)
      return [.callStarted(since: since)]
    case .ending(let since, let lastActive)
    where now >= lastActive.addingTimeInterval(timing.endGrace):
      phase = .idle
      return [.callEnded(start: since, end: lastActive)]
    default:
      return []
    }
  }

  /// Ends whatever is in progress at `now`, for when the plugin stops or the clock is reset.
  mutating func finish(at now: Date) -> [Transition] {
    defer { phase = .idle }
    switch phase {
    case .inCall(let since):
      return [.callEnded(start: since, end: max(since, now))]
    case .ending(let since, let lastActive):
      return [.callEnded(start: since, end: lastActive)]
    case .idle, .starting:
      return []
    }
  }
}
