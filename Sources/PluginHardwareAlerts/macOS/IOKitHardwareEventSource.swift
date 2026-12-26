#if os(macOS)
  import Foundation

  /// SCAFFOLD: the module owner implements this with `IOPSNotificationCreateRunLoopSource`
  /// (charger) and `IOServiceAddMatchingNotification` on `IOUSBHostDevice` (USB).
  @MainActor
  final class IOKitHardwareEventSource: HardwareEventSource {
    init() {}

    func start(watching: HardwareWatch, handler: @escaping @MainActor (HardwareEvent) -> Void) {}

    func stop() {}

    func readCharger() -> ChargerReading? { nil }
  }
#endif
