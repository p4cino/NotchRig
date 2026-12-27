import Foundation

/// The clock the teleprompter runs on, replaceable in tests.
struct TeleprompterClock: Sendable {
  /// Monotonic seconds. They do not count the time the Mac sleeps, like `sleep` below.
  var uptime: @MainActor @Sendable () -> TimeInterval
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    uptime: { ProcessInfo.processInfo.systemUptime },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .suspending) }
  )
}
