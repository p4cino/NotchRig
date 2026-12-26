/// Hardware abstraction for reading, observing, and adjusting system HUD channels.
@MainActor
protocol SystemHUDProvider: AnyObject {
  func readAll() -> [SystemHUDChannel: ChannelState]
  func startObserving(_ onReading: @escaping @MainActor (SystemHUDReading) -> Void)
  func stopObserving()
  func setLevel(_ level: Double, for channel: SystemHUDChannel) -> Bool
  func setMuted(_ muted: Bool, for channel: SystemHUDChannel) -> Bool
}
