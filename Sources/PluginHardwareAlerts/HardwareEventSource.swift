/// The only door to IOKit. The macOS implementation owns the notification port, run loop
/// source, iterators and callback box; a fake scripts events in tests.
@MainActor
protocol HardwareEventSource: AnyObject {
  /// Starts observing what `watching` names (nothing when it is empty) and delivers events to
  /// `handler` on the main actor. Existing USB devices arrive as `.usbPresent` before this
  /// returns. Calling it again first stops the previous observation.
  func start(watching: HardwareWatch, handler: @escaping @MainActor (HardwareEvent) -> Void)

  /// Synchronous and idempotent. No event is delivered after it returns.
  func stop()

  /// One registry read. `nil` when there is no `AppleSmartBattery` or it is unreadable.
  func readCharger() -> ChargerReading?
}
