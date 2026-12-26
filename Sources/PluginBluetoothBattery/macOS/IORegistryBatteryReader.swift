#if os(macOS)
  import Foundation
  import IOKit

  /// Reads `BatteryPercent` from the HID entries of the IORegistry.
  ///
  /// Apple's Magic Mouse, Keyboard and Trackpad, and some third-party HID accessories, publish the
  /// level there together with their Bluetooth `DeviceAddress`. Every read opens an iterator and
  /// releases it before returning, so there is no IOKit notification port or observer to tear down.
  /// Accessories without such an entry, AirPods among them, are simply absent from the result.
  @MainActor
  final class IORegistryBatteryReader: PeripheralBatteryReader {
    private static let classNames = ["AppleDeviceManagementHIDEventService", "IOHIDDevice"]
    private static let percentKey = "BatteryPercent"
    private static let addressKey = "DeviceAddress"

    func levels() -> [String: Int] {
      RegistryBatteryParser.levels(from: Self.classNames.flatMap(Self.entries(matching:)))
    }

    private static func entries(matching className: String) -> [RegistryBatteryEntry] {
      var iterator = io_iterator_t()
      guard
        IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator)
          == KERN_SUCCESS
      else { return [] }
      defer { IOObjectRelease(iterator) }

      var entries: [RegistryBatteryEntry] = []
      // Bind each service to its own constant: a `defer` that read a variable reassigned at the
      // bottom of the loop would release the next service instead of the one just read.
      while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
        defer { IOObjectRelease(service) }
        if let percent = number(percentKey, of: service) {
          entries.append(
            RegistryBatteryEntry(address: string(addressKey, of: service), percent: percent))
        }
      }
      return entries
    }

    private static func property(_ key: String, of service: io_registry_entry_t) -> Any? {
      IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue()
    }

    private static func number(_ key: String, of service: io_registry_entry_t) -> Int? {
      (property(key, of: service) as? NSNumber)?.intValue
    }

    private static func string(_ key: String, of service: io_registry_entry_t) -> String? {
      property(key, of: service) as? String
    }
  }
#endif
