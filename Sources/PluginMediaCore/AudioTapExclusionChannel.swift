import Foundation

/// The contract between `PluginPerAppAudio` (sender) and `PluginEqualizer` (receiver) about which
/// Core Audio process objects the Per-App Audio taps already own.
///
/// Plugins cannot import each other, so the two talk through `NotificationCenter`. Both used to
/// repeat the notification names and the `userInfo` key as string literals, so renaming one side
/// broke the other without a compile error. They now share this one definition.
public enum AudioTapExclusionChannel {
  /// Posted by Per-App Audio whenever the set of process objects it taps changes.
  public static let changedNotification = Notification.Name(
    "dev.notchhub.audio.perAppTappedProcesses")
  /// Posted by the Equalizer when it starts, to ask a running Per-App Audio to publish its set once.
  public static let requestNotification = Notification.Name(
    "dev.notchhub.audio.requestPerAppTappedProcesses")
  /// The `userInfo` key of `changedNotification`, whose value is a sorted `[UInt32]`.
  public static let objectIDsKey = "objectIDs"

  /// The `userInfo` of a `changedNotification` carrying `ids`.
  public static func userInfo(for ids: Set<UInt32>) -> [String: [UInt32]] {
    [objectIDsKey: ids.sorted()]
  }

  /// The IDs in a `changedNotification`; empty when the payload is missing or of another type.
  public static func objectIDs(from userInfo: [AnyHashable: Any]?) -> Set<UInt32> {
    Set(userInfo?[objectIDsKey] as? [UInt32] ?? [])
  }
}
