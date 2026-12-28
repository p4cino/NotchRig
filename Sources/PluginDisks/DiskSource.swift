import Foundation

/// A change in the set of mounted volumes.
enum DiskEvent: Hashable, Sendable {
  case mounted(DiskVolume)
  /// An unmount is about to be attempted. It can still fail, so the volume stays listed.
  case willUnmount(mountPath: String)
  /// The volume at this mount point is gone.
  case unmounted(mountPath: String)
  /// Something changed that has no volume attached, for example a rename. Read the list again.
  case rescan
}

/// A live subscription to mount events. Cancelling removes every observer; nothing is delivered
/// afterwards.
@MainActor
protocol DiskObservation: AnyObject {
  func cancel()
}

/// Where volumes come from. Implemented over `NSWorkspace` and `URL.resourceValues` on macOS.
///
/// It reads volume metadata only (name, format, capacity, flags) and never a volume's contents.
@MainActor
protocol DiskSource: AnyObject {
  /// Every visible mounted volume, with fresh capacities. A network share's capacity is read only
  /// when `includingNetworkCapacity` is set, because asking a stale share can block for seconds.
  func mountedVolumes(includingNetworkCapacity: Bool) -> [DiskVolume]
  /// Starts delivering events on the main actor. Passive: registers notification observers only.
  func observe(_ onEvent: @escaping @MainActor (DiskEvent) -> Void) -> any DiskObservation
}

/// Time for the model, replaced by a manual clock in tests.
struct DiskClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}
