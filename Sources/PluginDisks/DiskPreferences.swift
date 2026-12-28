import Foundation

/// User-adjustable behaviour of the Disks plugin.
struct DiskPreferences: Hashable, Codable, Sendable {
  /// A short Live Activity when a drive is connected.
  var showsConnectActivity = true
  /// Network shares (SMB, NFS, ...) are listed too. Off by default: they are not drives.
  var includesNetworkVolumes = false
  /// Mounted disk images (`.dmg`) are listed too. Off by default: they mount all the time.
  var includesDiskImages = false

  init() {}

  /// Tolerates missing and unknown values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read(_ key: CodingKeys, or fallback: Bool) -> Bool {
      (try? container.decodeIfPresent(Bool.self, forKey: key)) ?? fallback
    }
    showsConnectActivity = read(.showsConnectActivity, or: defaults.showsConnectActivity)
    includesNetworkVolumes = read(.includesNetworkVolumes, or: defaults.includesNetworkVolumes)
    includesDiskImages = read(.includesDiskImages, or: defaults.includesDiskImages)
  }
}
