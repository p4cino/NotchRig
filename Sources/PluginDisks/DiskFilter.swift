import Foundation

/// Decides which mounted volumes the plugin lists, announces and offers to eject.
enum DiskFilter {
  /// Mount points that belong to macOS itself. The boot volume and its companions are never
  /// something to eject.
  static func isSystemVolume(_ volume: DiskVolume) -> Bool {
    let path = volume.mountPath
    if path == "/" || path.isEmpty { return true }
    return ["/System", "/private", "/dev", "/home", "/net"].contains { prefix in
      path == prefix || path.hasPrefix(prefix + "/")
    }
  }

  /// A drive the user plugs in: removable or ejectable media, or anything that is not inside the
  /// Mac. An internal fixed disk is neither.
  static func isExternalMedia(_ volume: DiskVolume) -> Bool {
    volume.isRemovable || volume.isEjectable || !volume.isInternal
  }

  static func shouldList(_ volume: DiskVolume, preferences: DiskPreferences) -> Bool {
    guard !isSystemVolume(volume) else { return false }
    if !volume.isLocal { return preferences.includesNetworkVolumes }
    if volume.isDiskImage { return preferences.includesDiskImages }
    return isExternalMedia(volume)
  }

  /// The volumes to show, in a stable order: by name, then by mount point.
  static func listed(_ volumes: [DiskVolume], preferences: DiskPreferences) -> [DiskVolume] {
    volumes
      .filter { shouldList($0, preferences: preferences) }
      .sorted {
        ($0.displayName.lowercased(), $0.mountPath) < ($1.displayName.lowercased(), $1.mountPath)
      }
  }
}
