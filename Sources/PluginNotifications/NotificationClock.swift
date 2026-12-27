import Foundation

/// Injectable clock for transient Live Activity expiration so tests run deterministically.
struct NotificationClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}
