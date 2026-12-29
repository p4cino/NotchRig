import Foundation

/// What the plugin knows about one mounted volume. Metadata only: nothing here comes from reading
/// the volume's contents.
struct DiskVolume: Hashable, Identifiable, Sendable {
  /// Where the volume is mounted, for example `/Volumes/Backup`. Unique among mounted volumes.
  let mountPath: String
  let name: String
  /// A human-readable format name such as "APFS" or "ExFAT". Empty when macOS does not say.
  let filesystem: String
  let totalBytes: Int64?
  let availableBytes: Int64?
  let isRemovable: Bool
  let isInternal: Bool
  let isEjectable: Bool
  /// `false` for a volume on a file server (SMB, NFS, AFP, WebDAV).
  let isLocal: Bool
  /// A mounted `.dmg` or other disk image.
  let isDiskImage: Bool

  var id: String { mountPath }

  init(
    mountPath: String,
    name: String,
    filesystem: String = "",
    totalBytes: Int64? = nil,
    availableBytes: Int64? = nil,
    isRemovable: Bool = false,
    isInternal: Bool = false,
    isEjectable: Bool = true,
    isLocal: Bool = true,
    isDiskImage: Bool = false
  ) {
    self.mountPath = mountPath
    self.name = name
    self.filesystem = filesystem
    self.totalBytes = totalBytes.flatMap { $0 > 0 ? $0 : nil }
    self.availableBytes = availableBytes.flatMap { $0 >= 0 ? $0 : nil }
    self.isRemovable = isRemovable
    self.isInternal = isInternal
    self.isEjectable = isEjectable
    self.isLocal = isLocal
    self.isDiskImage = isDiskImage
  }

  /// The name to show: the volume's own, or the last path component when it has none.
  var displayName: String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return trimmed }
    let last = mountPath.split(separator: "/").last.map(String.init) ?? ""
    return last.isEmpty ? L10n.string("Untitled") : last
  }

  /// Bytes in use, when both capacities are known and consistent.
  var usedBytes: Int64? {
    guard let totalBytes, let availableBytes, availableBytes <= totalBytes else { return nil }
    return totalBytes - availableBytes
  }

  /// `0...1`, or `nil` when the capacities are unknown.
  var usedFraction: Double? {
    guard let totalBytes, let usedBytes else { return nil }
    return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
  }
}
