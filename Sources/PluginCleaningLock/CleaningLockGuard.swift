import Foundation

/// Events emitted by the platform input guard while Cleaning Lock is active.
public enum CleaningLockGuardEvent: Hashable, Sendable {
  /// Escape was pressed. If `triggeredFailsafe` is true, the guard has already disabled the event
  /// tap and passed the 5th Esc through unmodified.
  case escapeKeyDown(isAutoRepeat: Bool, monotonicNow: TimeInterval, triggeredFailsafe: Bool)
  case tapDisabledByTimeout
  case tapDisabledByUserInput
  case systemSleep
  case displayConfigurationChanged
}

/// Platform clock providing both wall time (for display) and monotonic seconds (for failsafe and
/// auto-unlock deadlines).
public struct CleaningLockClock: Sendable {
  public var wallNow: @MainActor @Sendable () -> Date
  public var monotonicNow: @Sendable () -> TimeInterval
  public var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  public init(
    wallNow: @escaping @MainActor @Sendable () -> Date,
    monotonicNow: @escaping @Sendable () -> TimeInterval,
    sleep: @escaping @MainActor @Sendable (TimeInterval) async throws -> Void
  ) {
    self.wallNow = wallNow
    self.monotonicNow = monotonicNow
    self.sleep = sleep
  }

  public static let system: Self = {
    let origin = ContinuousClock.now
    return Self(
      wallNow: { Date() },
      monotonicNow: {
        let elapsed = origin.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds)
          + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000
      },
      sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
    )
  }()
}

/// Accessibility trust probe & lazy prompt abstraction.
public protocol CleaningLockPermissionClient: Sendable {
  func isTrusted() -> Bool
  func requestAccess() -> Bool
}

/// Platform event-tap + overlay guard abstraction.
@MainActor
public protocol CleaningLockGuard: AnyObject {
  /// Whether macOS Secure Event Input is currently enabled (prevents CGEventTap from seeing keys,
  /// including Esc).
  func isSecureEventInputEnabled() -> Bool

  /// Installs the input tap and overlay windows. Returns `false` if creation fails (leaving no
  /// tap, no overlays, and no observers active).
  func activate(
    autoUnlockAt: Date,
    clock: CleaningLockClock,
    onEvent: @escaping @MainActor @Sendable (CleaningLockGuardEvent) -> Void
  ) -> Bool

  /// Updates the overlay status text while locked (for example, escape press count).
  func updateOverlay(escapeCount: Int, requiredEscapes: Int, autoUnlockAt: Date)

  /// Synchronously disables and removes the tap, closes all overlay windows, and detaches all
  /// observers. Must be strictly idempotent.
  func deactivate()
}
