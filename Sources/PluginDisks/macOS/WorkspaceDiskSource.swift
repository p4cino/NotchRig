#if os(macOS)
  import AppKit
  import DiskArbitration
  import Foundation

  /// Reads volumes through `FileManager` and `URL.resourceValues`, and watches mounts through
  /// `NSWorkspace` notifications. Creating it touches nothing.
  @MainActor
  final class WorkspaceDiskSource: DiskSource {
    private static let flagKeys: [URLResourceKey] = [
      .volumeNameKey, .volumeLocalizedFormatDescriptionKey, .volumeIsRemovableKey,
      .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsLocalKey,
    ]
    private static let capacityKeys: [URLResourceKey] = [
      .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
    ]

    /// Created on first use, to tell disk images from drives. Describing a disk reads metadata
    /// only and needs no scheduling.
    private var arbitrationSession: DASession?

    func mountedVolumes(includingNetworkCapacity: Bool) -> [DiskVolume] {
      // Prefetch nothing that could touch a network share: only `volumeIsLocal` is asked for here.
      let urls =
        FileManager.default.mountedVolumeURLs(
          includingResourceValuesForKeys: [.volumeIsLocalKey], options: [.skipHiddenVolumes]) ?? []
      return urls.compactMap { volume(at: $0, includingNetworkCapacity: includingNetworkCapacity) }
    }

    func observe(
      _ onEvent: @escaping @MainActor (DiskEvent) -> Void
    ) -> any DiskObservation {
      WorkspaceDiskObservation(source: self, onEvent: onEvent)
    }

    func volume(at url: URL, includingNetworkCapacity: Bool = true) -> DiskVolume? {
      guard let values = try? url.resourceValues(forKeys: Set(Self.flagKeys)) else {
        return nil
      }
      let isLocal = values.volumeIsLocal ?? true
      var total: Int64?
      var available: Int64?
      if isLocal || includingNetworkCapacity,
        let capacity = try? url.resourceValues(forKeys: Set(Self.capacityKeys))
      {
        total = capacity.volumeTotalCapacity.map(Int64.init)
        available = capacity.volumeAvailableCapacity.map(Int64.init)
      }
      return DiskVolume(
        mountPath: Self.mountPath(of: url),
        name: values.volumeName ?? "",
        filesystem: values.volumeLocalizedFormatDescription ?? "",
        totalBytes: total,
        availableBytes: available,
        isRemovable: values.volumeIsRemovable ?? false,
        // Unknown counts as internal: a volume macOS cannot describe is not offered for eject.
        isInternal: values.volumeIsInternal ?? true,
        isEjectable: values.volumeIsEjectable ?? false,
        isLocal: isLocal,
        isDiskImage: isLocal && isDiskImage(at: url)
      )
    }

    nonisolated static func mountPath(of url: URL) -> String {
      url.standardizedFileURL.path
    }

    /// A mounted disk image sits on a virtual device that DiskArbitration describes as such.
    private func isDiskImage(at url: URL) -> Bool {
      let session = arbitrationSession ?? DASessionCreate(kCFAllocatorDefault)
      arbitrationSession = session
      guard let session,
        let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
        let description = DADiskCopyDescription(disk) as? [String: Any]
      else { return false }
      let deviceProtocol = description[kDADiskDescriptionDeviceProtocolKey as String] as? String
      let model = description[kDADiskDescriptionDeviceModelKey as String] as? String
      return deviceProtocol == "Virtual Interface" || model == "Disk Image"
    }
  }

  /// The `NSWorkspace` observers. Cancelling removes them; a notification already queued for the
  /// main thread is dropped.
  @MainActor
  final class WorkspaceDiskObservation: DiskObservation {
    private var tokens: [any NSObjectProtocol] = []
    private var onEvent: (@MainActor (DiskEvent) -> Void)?
    private weak var source: WorkspaceDiskSource?

    init(source: WorkspaceDiskSource, onEvent: @escaping @MainActor (DiskEvent) -> Void) {
      self.source = source
      self.onEvent = onEvent
      let center = NSWorkspace.shared.notificationCenter
      func observe(
        _ name: Notification.Name,
        _ handle: @escaping @MainActor (WorkspaceDiskObservation, URL?) -> Void
      ) -> any NSObjectProtocol {
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
          let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
          MainActor.assumeIsolated {
            if let self { handle(self, url) }
          }
        }
      }
      tokens = [
        observe(NSWorkspace.didMountNotification) { observation, url in
          observation.didMount(url)
        },
        observe(NSWorkspace.willUnmountNotification) { observation, url in
          guard let url else { return }
          observation.send(.willUnmount(mountPath: WorkspaceDiskSource.mountPath(of: url)))
        },
        observe(NSWorkspace.didUnmountNotification) { observation, url in
          guard let url else { return }
          observation.send(.unmounted(mountPath: WorkspaceDiskSource.mountPath(of: url)))
        },
        observe(NSWorkspace.didRenameVolumeNotification) { observation, _ in
          observation.send(.rescan)
        },
      ]
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      let center = NSWorkspace.shared.notificationCenter
      for token in tokens {
        center.removeObserver(token)
      }
      tokens.removeAll()
      onEvent = nil
    }

    private func didMount(_ url: URL?) {
      // A notification queued before `cancel()` must not read anything.
      guard onEvent != nil else { return }
      if let url, let volume = source?.volume(at: url) {
        send(.mounted(volume))
      } else {
        send(.rescan)
      }
    }

    private func send(_ event: DiskEvent) {
      onEvent?(event)
    }
  }

  /// Unmounts and ejects through `NSWorkspace`. That call never forces: it fails when a file on
  /// the volume is open. Once started it cannot be cancelled: if the plugin stops meanwhile, the
  /// eject still completes but its result is not shown.
  @MainActor
  final class WorkspaceDiskEjector: DiskEjecting {
    func eject(mountPath: String) async throws {
      let url = URL(fileURLWithPath: mountPath, isDirectory: true)
      // The call blocks until the volume is unmounted, so it must not run on the main thread.
      try await Task.detached(priority: .userInitiated) {
        try NSWorkspace.shared.unmountAndEjectDevice(at: url)
      }.value
    }
  }
#endif
