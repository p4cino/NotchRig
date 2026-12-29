import Foundation
import NotchPluginSDK

/// Text for sizes and Live Activities. Pure and locale-independent, so tests are exact.
enum DiskFormatting {
  /// Decimal units, as Finder shows them: "512 MB", "1.5 TB".
  static func bytes(_ count: Int64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB", "PB"]
    var value = Double(max(0, count))
    var index = 0
    while value >= 1000, index < units.count - 1 {
      value /= 1000
      index += 1
    }
    if index == 0 { return "\(Int(value)) B" }
    // Round the way the text is shown, so 999.9 KB reads "1 MB" and never "1000 KB".
    let rounded = value < 10 ? (value * 10).rounded() / 10 : value.rounded()
    if rounded >= 1000, index < units.count - 1 {
      return "1 \(units[index + 1])"
    }
    if rounded < 10 {
      let tenths = Int((rounded * 10).rounded())
      let whole = tenths / 10
      return tenths % 10 == 0
        ? "\(whole) \(units[index])" : "\(whole).\(tenths % 10) \(units[index])"
    }
    return "\(Int(rounded)) \(units[index])"
  }

  static func freeSpace(_ volume: DiskVolume) -> String? {
    volume.availableBytes.map { L10n.format("%@ free", bytes($0)) }
  }

  /// "ExFAT · 412 GB used · 588 GB free", leaving out what is unknown.
  static func detail(_ volume: DiskVolume) -> String {
    var parts: [String] = []
    if !volume.filesystem.isEmpty { parts.append(volume.filesystem) }
    if let used = volume.usedBytes { parts.append(L10n.format("%@ used", bytes(used))) }
    if let free = freeSpace(volume) { parts.append(free) }
    return parts.joined(separator: " · ")
  }

  static func symbol(for volume: DiskVolume) -> String {
    if !volume.isLocal { return "network" }
    if volume.isDiskImage { return "opticaldiscdrive" }
    if volume.isRemovable && volume.isInternal { return "sdcard" }
    return volume.isRemovable ? "externaldrive.badge.plus" : "externaldrive"
  }
}

/// The Live Activities this plugin publishes.
enum DiskActivities {
  /// Prefix of every "connected" activity key. The model matches activities by it, so it must be
  /// defined once: a second copy drifting would leave `endActivity` matching nothing.
  static let connectedPrefix = "connected."

  static func connectedKey(_ mountPath: String) -> String { connectedPrefix + mountPath }
  static func connectedKey(_ volume: DiskVolume) -> String { connectedKey(volume.mountPath) }
  static func ejectedKey(_ volume: DiskVolume) -> String { "ejected." + volume.mountPath }

  static func connected(_ volume: DiskVolume) -> LiveActivity {
    LiveActivity(
      key: connectedKey(volume),
      title: L10n.format("%@ connected", volume.displayName),
      systemImage: "externaldrive.fill",
      content: .text(DiskFormatting.freeSpace(volume) ?? L10n.string("Connected")),
      priority: .standard
    )
  }

  static func safeToRemove(_ volume: DiskVolume) -> LiveActivity {
    LiveActivity(
      key: ejectedKey(volume),
      title: L10n.format("%@ ejected", volume.displayName),
      systemImage: "checkmark.circle.fill",
      content: .text(L10n.string("Safe to remove")),
      priority: .standard
    )
  }
}
