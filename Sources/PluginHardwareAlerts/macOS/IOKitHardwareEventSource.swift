#if os(macOS)
  import AppKit
  import Foundation
  import IOKit
  import IOKit.ps

  /// Holds the handler the C callbacks reach. `stop()` nils it, so a callback that somehow runs
  /// late finds nothing to call.
  @MainActor
  private final class EventCallbackBox {
    var handler: (@MainActor (HardwareEvent) -> Void)?
  }

  private func powerSourceDidChange(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let box = Unmanaged<EventCallbackBox>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
      box.handler?(.powerSourceChanged)
    }
  }

  private func usbDevicesDidArrive(_ context: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    guard let context else { return }
    let box = Unmanaged<EventCallbackBox>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
      IOKitHardwareEventSource.drainArrivals(iterator) { box.handler?(.usbArrived($0)) }
    }
  }

  private func usbDevicesDidTerminate(
    _ context: UnsafeMutableRawPointer?, _ iterator: io_iterator_t
  ) {
    guard let context else { return }
    let box = Unmanaged<EventCallbackBox>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
      IOKitHardwareEventSource.drainRemovals(iterator) { box.handler?(.usbRemoved(entryID: $0)) }
    }
  }

  /// Public IOKit only: an `IOPSNotificationCreateRunLoopSource` for the charger, and matching
  /// notifications on `IOUSBHostDevice` for USB. Reads the registry; asks for no permission and
  /// polls nothing. Everything runs on the main run loop in `.commonModes`.
  @MainActor
  final class IOKitHardwareEventSource: HardwareEventSource {
    private var box: EventCallbackBox?
    private var powerSource: CFRunLoopSource?
    private var notificationPort: IONotificationPortRef?
    private var portSource: CFRunLoopSource?
    private var arrivalIterator: io_iterator_t = IO_OBJECT_NULL
    private var terminationIterator: io_iterator_t = IO_OBJECT_NULL
    private var wakeObserver: (any NSObjectProtocol)?

    init() {}

    isolated deinit {
      stop()
    }

    func start(watching: HardwareWatch, handler: @escaping @MainActor (HardwareEvent) -> Void) {
      stop()
      guard !watching.isEmpty else { return }
      let box = EventCallbackBox()
      box.handler = handler
      self.box = box
      let refcon = Unmanaged.passUnretained(box).toOpaque()

      if watching.contains(.charger) {
        startPowerSource(refcon: refcon)
      }
      if watching.contains(.usb) {
        startUSB(refcon: refcon, box: box)
        // Devices re-enumerate after sleep; the model needs to know not to judge them at once.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
          forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
          MainActor.assumeIsolated {
            box.handler?(.woke)
          }
        }
      }
    }

    /// Order: iterators, run loop sources, port, then the box.
    func stop() {
      if let wakeObserver {
        NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        self.wakeObserver = nil
      }
      box?.handler = nil
      if arrivalIterator != IO_OBJECT_NULL {
        IOObjectRelease(arrivalIterator)
        arrivalIterator = IO_OBJECT_NULL
      }
      if terminationIterator != IO_OBJECT_NULL {
        IOObjectRelease(terminationIterator)
        terminationIterator = IO_OBJECT_NULL
      }
      if let source = powerSource {
        powerSource = nil
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopSourceInvalidate(source)
      }
      if let source = portSource {
        portSource = nil
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
      }
      if let port = notificationPort {
        notificationPort = nil
        IONotificationPortDestroy(port)
      }
      box = nil
    }

    // MARK: Charger

    func readCharger() -> ChargerReading? {
      let service = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
      guard service != IO_OBJECT_NULL else { return nil }
      defer { IOObjectRelease(service) }
      return Self.properties(of: service).flatMap { ChargerReading(registry: $0) }
    }

    private func startPowerSource(refcon: UnsafeMutableRawPointer) {
      guard
        let source = IOPSNotificationCreateRunLoopSource(powerSourceDidChange, refcon)?
          .takeRetainedValue()
      else {
        return
      }
      powerSource = source
      CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    // MARK: USB

    private func startUSB(refcon: UnsafeMutableRawPointer, box: EventCallbackBox) {
      guard let port = IONotificationPortCreate(kIOMainPortDefault),
        let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue()
      else {
        return
      }
      notificationPort = port
      portSource = source
      CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

      // Each call consumes its matching dictionary, so each gets its own.
      var arrivals: io_iterator_t = IO_OBJECT_NULL
      if IOServiceAddMatchingNotification(
        port, kIOFirstMatchNotification, IOServiceMatching("IOUSBHostDevice"),
        usbDevicesDidArrive, refcon, &arrivals) == KERN_SUCCESS
      {
        arrivalIterator = arrivals
        // Draining arms the notification. What is already attached only teaches baselines.
        Self.drainArrivals(arrivals) { box.handler?(.usbPresent($0)) }
      }

      var removals: io_iterator_t = IO_OBJECT_NULL
      if IOServiceAddMatchingNotification(
        port, kIOTerminatedNotification, IOServiceMatching("IOUSBHostDevice"),
        usbDevicesDidTerminate, refcon, &removals) == KERN_SUCCESS
      {
        terminationIterator = removals
        Self.drainRemovals(removals) { _ in }
      }
    }

    static func drainArrivals(_ iterator: io_iterator_t, _ deliver: (USBLink) -> Void) {
      while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
        defer { IOObjectRelease(service) }
        var entryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS,
          let registry = properties(of: service),
          let link = USBLink(registry: registry, entryID: entryID)
        else {
          continue
        }
        deliver(link)
      }
    }

    static func drainRemovals(_ iterator: io_iterator_t, _ deliver: (UInt64) -> Void) {
      while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
        defer { IOObjectRelease(service) }
        var entryID: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS {
          deliver(entryID)
        }
      }
    }

    private static func properties(of service: io_service_t) -> [String: Any]? {
      var properties: Unmanaged<CFMutableDictionary>?
      guard
        IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
          == KERN_SUCCESS,
        let dictionary = properties?.takeRetainedValue()
      else {
        return nil
      }
      return dictionary as? [String: Any]
    }
  }
#endif
