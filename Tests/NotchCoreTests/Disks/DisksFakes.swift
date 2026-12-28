import Foundation

@testable import PluginDisks

extension DiskVolume {
  static let backup = DiskVolume(
    mountPath: "/Volumes/Backup", name: "Backup", filesystem: "ExFAT",
    totalBytes: 1_000_000_000_000, availableBytes: 588_000_000_000,
    isRemovable: false, isInternal: false, isEjectable: true)
  static let stick = DiskVolume(
    mountPath: "/Volumes/STICK", name: "STICK", filesystem: "MS-DOS (FAT32)",
    totalBytes: 32_000_000_000, availableBytes: 30_500_000_000,
    isRemovable: true, isInternal: false, isEjectable: true)
  static let share = DiskVolume(
    mountPath: "/Volumes/Projects", name: "Projects", filesystem: "SMB",
    totalBytes: 4_000_000_000_000, availableBytes: 1_000_000_000_000,
    isRemovable: false, isInternal: false, isEjectable: true, isLocal: false)
  static let image = DiskVolume(
    mountPath: "/Volumes/Installer", name: "Installer", filesystem: "APFS",
    totalBytes: 2_000_000_000, availableBytes: 500_000_000,
    isRemovable: false, isInternal: false, isEjectable: true, isDiskImage: true)
  static let boot = DiskVolume(
    mountPath: "/", name: "Macintosh HD", filesystem: "APFS",
    totalBytes: 500_000_000_000, availableBytes: 100_000_000_000,
    isRemovable: false, isInternal: true, isEjectable: false)
  static let internalData = DiskVolume(
    mountPath: "/Volumes/Data2", name: "Data2", filesystem: "APFS",
    totalBytes: 500_000_000_000, availableBytes: 100_000_000_000,
    isRemovable: false, isInternal: true, isEjectable: false)
  static let sdCard = DiskVolume(
    mountPath: "/Volumes/SD", name: "SD", filesystem: "ExFAT",
    totalBytes: 64_000_000_000, availableBytes: 10_000_000_000,
    isRemovable: true, isInternal: true, isEjectable: true)

  func with(availableBytes: Int64?) -> DiskVolume {
    DiskVolume(
      mountPath: mountPath, name: name, filesystem: filesystem, totalBytes: totalBytes,
      availableBytes: availableBytes, isRemovable: isRemovable, isInternal: isInternal,
      isEjectable: isEjectable, isLocal: isLocal, isDiskImage: isDiskImage)
  }
}

/// A scripted set of volumes. It delivers events even after `cancel()`, so tests can prove that
/// the model, not the fake, drops late events.
@MainActor
final class DisksFakeSource: DiskSource {
  @MainActor
  final class Observation: DiskObservation {
    private(set) var cancelCount = 0
    var isCancelled: Bool { cancelCount > 0 }

    func cancel() {
      cancelCount += 1
    }
  }

  var volumes: [DiskVolume] = []
  private(set) var snapshotCount = 0
  private(set) var observations: [Observation] = []
  /// "observe" and "snapshot" in the order they were called.
  private(set) var callLog: [String] = []
  private var onEvent: (@MainActor (DiskEvent) -> Void)?

  var liveObservations: Int { observations.filter { !$0.isCancelled }.count }

  /// The `includingNetworkCapacity` argument of each snapshot.
  private(set) var networkCapacityRequests: [Bool] = []

  func mountedVolumes(includingNetworkCapacity: Bool) -> [DiskVolume] {
    snapshotCount += 1
    networkCapacityRequests.append(includingNetworkCapacity)
    callLog.append("snapshot")
    return volumes
  }

  func observe(_ onEvent: @escaping @MainActor (DiskEvent) -> Void) -> any DiskObservation {
    let observation = Observation()
    observations.append(observation)
    callLog.append("observe")
    self.onEvent = onEvent
    return observation
  }

  /// Mounts a volume both in the snapshot and as an event, as the real system does.
  func mount(_ volume: DiskVolume) {
    volumes.append(volume)
    onEvent?(.mounted(volume))
  }

  func willUnmount(_ volume: DiskVolume) {
    onEvent?(.willUnmount(mountPath: volume.mountPath))
  }

  func unmount(_ volume: DiskVolume) {
    volumes.removeAll { $0.mountPath == volume.mountPath }
    onEvent?(.unmounted(mountPath: volume.mountPath))
  }

  /// Delivers an event without touching the snapshot.
  func emit(_ event: DiskEvent) {
    onEvent?(event)
  }
}

/// An ejector that never touches a real volume. The test decides when and how each eject ends.
@MainActor
final class DisksFakeEjector: DiskEjecting {
  private(set) var ejected: [String] = []
  /// When `true`, `eject` waits for `finish(_:)`.
  var holds = false
  var failure: (any Error)?
  private var pending: [CheckedContinuation<Void, any Error>] = []

  func eject(mountPath: String) async throws {
    ejected.append(mountPath)
    if holds {
      try await withCheckedThrowingContinuation { pending.append($0) }
    }
    if let failure { throw failure }
  }

  func finish(_ error: (any Error)? = nil) {
    guard !pending.isEmpty else { return }
    let continuation = pending.removeFirst()
    if let error {
      continuation.resume(throwing: error)
    } else {
      continuation.resume()
    }
  }
}

struct DisksBusyError: LocalizedError {
  var errorDescription: String? { "The disk is in use by another application." }
}
