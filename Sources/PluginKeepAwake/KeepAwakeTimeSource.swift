import Foundation

/// The clock Keep Awake sessions run on, replaceable in tests.
struct KeepAwakeTimeSource: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}
