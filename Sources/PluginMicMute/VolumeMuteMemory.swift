/// Mutes a device that has no mute switch by setting its volume to zero, and remembers the level so
/// unmuting restores it. Kept free of CoreAudio so the bookkeeping can be tested anywhere.
struct VolumeMuteMemory<Device: Hashable> {
  private var remembered: [Device: Float32] = [:]

  /// The volume to write, or `nil` if the device is already in the requested state.
  mutating func volume(for device: Device, muting isMuted: Bool, current: Float32) -> Float32? {
    let isSilent = current <= 0
    // Writing again would overwrite the remembered level with zero.
    guard isSilent != isMuted else { return nil }
    if isMuted {
      remembered[device] = current
      return 0
    }
    // Nothing remembered means someone else silenced the device; full volume is the safe default.
    return remembered.removeValue(forKey: device) ?? 1
  }
}
