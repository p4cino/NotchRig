import Foundation

/// Persisted settings for Cleaning Lock.
///
/// The auto-unlock timeout is strictly clamped to `30...300` seconds so the lock can never
/// become indefinite.
public struct CleaningLockConfiguration: Codable, Hashable, Sendable {
  public static let minimumAutoUnlockSeconds = 30
  public static let maximumAutoUnlockSeconds = 300
  public static let defaultAutoUnlockSeconds = 60

  public static let autoUnlockRange = minimumAutoUnlockSeconds...maximumAutoUnlockSeconds

  public var autoUnlockSeconds: Int {
    didSet {
      autoUnlockSeconds = Self.clampAutoUnlockSeconds(autoUnlockSeconds)
    }
  }

  public init(autoUnlockSeconds: Int = Self.defaultAutoUnlockSeconds) {
    self.autoUnlockSeconds = Self.clampAutoUnlockSeconds(autoUnlockSeconds)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let raw =
      try container.decodeIfPresent(Int.self, forKey: .autoUnlockSeconds)
      ?? Self.defaultAutoUnlockSeconds
    self.autoUnlockSeconds = Self.clampAutoUnlockSeconds(raw)
  }

  public static func clampAutoUnlockSeconds(_ seconds: Int) -> Int {
    min(max(seconds, minimumAutoUnlockSeconds), maximumAutoUnlockSeconds)
  }
}

/// Why a Cleaning Lock session ended.
public enum CleaningLockUnlockReason: Hashable, Sendable {
  case escapeFailsafe
  case timeout
  case userAction
  case tapDisabled
  case tapCreationFailed
  case secureEventInputActive
  case systemSleep
  case displayConfigurationChanged
  case pluginStopped

  public var message: String {
    switch self {
    case .escapeFailsafe:
      L10n.string("Unlocked with 5× Esc failsafe.")
    case .timeout:
      L10n.string("Unlocked automatically when the safety timer expired.")
    case .userAction:
      L10n.string("Cleaning Lock unlocked.")
    case .tapDisabled:
      L10n.string("Unlocked automatically because macOS disabled input interception.")
    case .tapCreationFailed:
      L10n.string("Could not start Cleaning Lock because input interception failed.")
    case .secureEventInputActive:
      L10n.string(
        "Cannot start Cleaning Lock while Secure Event Input is active (for example in a password field)."
      )
    case .systemSleep:
      L10n.string("Unlocked automatically because the screen or Mac went to sleep.")
    case .displayConfigurationChanged:
      L10n.string("Unlocked automatically because displays changed.")
    case .pluginStopped:
      L10n.string("Unlocked because Cleaning Lock was turned off.")
    }
  }

  public var isFailure: Bool {
    switch self {
    case .tapDisabled, .tapCreationFailed, .secureEventInputActive:
      true
    default:
      false
    }
  }
}

/// Current state of the lock.
public enum CleaningLockState: Hashable, Sendable {
  case unlocked
  case locked(
    startedAt: Date,
    autoUnlockAt: Date,
    escapeCount: Int
  )

  public var isLocked: Bool {
    if case .locked = self { return true }
    return false
  }
}

/// Result of feeding an event into `CleaningLockStateMachine`.
public enum CleaningLockTransition: Hashable, Sendable {
  case ignored
  case locked(autoUnlockSeconds: Int)
  case escapeProgress(count: Int, required: Int)
  case unlocked(reason: CleaningLockUnlockReason)
}

/// Rolling-window tracker for the `5× Esc` failsafe.
///
/// Uses monotonic timestamps (seconds) so wall-clock jumps (NTP, DST) can never prevent unlocking.
public struct CleaningLockEscapeTracker: Sendable {
  public static let requiredPresses = 5
  public static let windowSeconds: TimeInterval = 5.0

  private var timestamps: [TimeInterval] = []

  public init() {}

  public mutating func reset() {
    timestamps.removeAll(keepingCapacity: false)
  }

  /// Records an Escape key-down at monotonic time `at` and returns the count within the rolling
  /// window. Auto-repeated key-down events are ignored so a resting cloth on Esc cannot trigger
  /// accidental unlocking.
  public mutating func recordEscapeKeyDown(at monotonicNow: TimeInterval, isAutoRepeat: Bool)
    -> (count: Int, unlocked: Bool)
  {
    prune(at: monotonicNow)
    guard !isAutoRepeat else {
      return (timestamps.count, false)
    }
    timestamps.append(monotonicNow)
    if timestamps.count >= Self.requiredPresses {
      let finalCount = timestamps.count
      timestamps.removeAll(keepingCapacity: false)
      return (finalCount, true)
    }
    return (timestamps.count, false)
  }

  public mutating func currentCount(at monotonicNow: TimeInterval) -> Int {
    prune(at: monotonicNow)
    return timestamps.count
  }

  private mutating func prune(at monotonicNow: TimeInterval) {
    let cutoff = monotonicNow - Self.windowSeconds
    timestamps.removeAll { timestamp in
      // Guard against non-monotonic jumps while preserving valid rolling window entries.
      timestamp < cutoff || timestamp > monotonicNow
    }
  }
}

/// Pure, Linux-testable state machine guaranteeing both the `5× Esc` failsafe and the mandatory
/// hard-capped auto-timeout safety net.
public struct CleaningLockStateMachine: Sendable {
  public static let escapeRequiredPresses = CleaningLockEscapeTracker.requiredPresses
  public static let escapeWindowSeconds = CleaningLockEscapeTracker.windowSeconds

  public private(set) var state: CleaningLockState = .unlocked
  public private(set) var lastUnlockReason: CleaningLockUnlockReason?

  private var monotonicAutoUnlockDeadline: TimeInterval?
  private var escapeTracker = CleaningLockEscapeTracker()

  public init() {}

  /// Begins a lock session with a hard-capped timeout in `30...300` seconds.
  public mutating func lock(
    requestedSeconds: Int,
    wallNow: Date,
    monotonicNow: TimeInterval
  ) -> CleaningLockTransition {
    guard !state.isLocked else { return .ignored }
    let clamped = CleaningLockConfiguration.clampAutoUnlockSeconds(requestedSeconds)
    let duration = TimeInterval(clamped)
    escapeTracker.reset()
    monotonicAutoUnlockDeadline = monotonicNow + duration
    lastUnlockReason = nil
    state = .locked(
      startedAt: wallNow,
      autoUnlockAt: wallNow.addingTimeInterval(duration),
      escapeCount: 0
    )
    return .locked(autoUnlockSeconds: clamped)
  }

  /// Records an Escape key-down event. Always updates the failsafe counter before any swallow
  /// decision can be made by the caller.
  public mutating func recordEscapeKeyDown(
    monotonicNow: TimeInterval,
    isAutoRepeat: Bool
  ) -> CleaningLockTransition {
    guard case .locked(let startedAt, let autoUnlockAt, _) = state else {
      return .ignored
    }
    let result = escapeTracker.recordEscapeKeyDown(at: monotonicNow, isAutoRepeat: isAutoRepeat)
    if result.unlocked {
      return unlock(reason: .escapeFailsafe)
    }
    state = .locked(startedAt: startedAt, autoUnlockAt: autoUnlockAt, escapeCount: result.count)
    return .escapeProgress(count: result.count, required: Self.escapeRequiredPresses)
  }

  /// Checks whether the hard-capped monotonic safety timeout has elapsed.
  public mutating func checkTimeout(monotonicNow: TimeInterval) -> CleaningLockTransition {
    guard state.isLocked, let deadline = monotonicAutoUnlockDeadline else {
      return .ignored
    }
    if monotonicNow >= deadline {
      return unlock(reason: .timeout)
    }
    return .ignored
  }

  /// Remaining seconds until the monotonic auto-unlock deadline, or `nil` when unlocked.
  public func remainingTimeout(monotonicNow: TimeInterval) -> TimeInterval? {
    guard state.isLocked, let deadline = monotonicAutoUnlockDeadline else { return nil }
    return max(0, deadline - monotonicNow)
  }

  /// Prunes expired Escape presses so UI counters stay accurate.
  public mutating func refreshEscapeCount(monotonicNow: TimeInterval) -> Int {
    guard case .locked(let startedAt, let autoUnlockAt, _) = state else { return 0 }
    let count = escapeTracker.currentCount(at: monotonicNow)
    state = .locked(startedAt: startedAt, autoUnlockAt: autoUnlockAt, escapeCount: count)
    return count
  }

  /// Immediately unlocks the session (fail-open).
  @discardableResult
  public mutating func failOpen(reason: CleaningLockUnlockReason) -> CleaningLockTransition {
    guard state.isLocked else {
      lastUnlockReason = reason
      return .ignored
    }
    return unlock(reason: reason)
  }

  private mutating func unlock(reason: CleaningLockUnlockReason) -> CleaningLockTransition {
    escapeTracker.reset()
    monotonicAutoUnlockDeadline = nil
    state = .unlocked
    lastUnlockReason = reason
    return .unlocked(reason: reason)
  }
}
