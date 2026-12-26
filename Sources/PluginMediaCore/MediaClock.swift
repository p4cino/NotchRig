import Foundation

/// The clock playback runs on, replaceable in tests.
public struct MediaClock: Sendable {
  public var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  public var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  public init(
    now: @escaping @MainActor @Sendable () -> Date,
    sleep: @escaping @MainActor @Sendable (TimeInterval) async throws -> Void
  ) {
    self.now = now
    self.sleep = sleep
  }

  public static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}
