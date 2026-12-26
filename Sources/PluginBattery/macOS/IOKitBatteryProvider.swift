#if os(macOS)
  import AppKit
  import Foundation
  import IOKit
  import IOKit.ps

  @MainActor
  private final class PowerSourceCallbackBox {
    var onChange: (@MainActor () -> Void)?
  }

  private func powerSourceChanged(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let box = Unmanaged<PowerSourceCallbackBox>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
      box.onChange?()
    }
  }

  /// Reads battery telemetry from IOKit and observes power source and low-power mode changes.
  @MainActor
  final class IOKitBatteryProvider: NSObject, BatteryProvider {
    private var runLoopSource: CFRunLoopSource?
    private var callbackBox: PowerSourceCallbackBox?
    private var powerStateObserver: (any NSObjectProtocol)?
    private var isObserving = false

    isolated deinit {
      stopObserving()
    }

    func readSnapshot() -> BatterySnapshot {
      let sources = readRawPowerSources()
      let estimate = IOPSGetTimeRemainingEstimate()
      let isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
      let watts = readWatts()
      return BatterySnapshot.parse(
        sources: sources,
        isLowPowerMode: isLowPowerMode,
        fallbackTimeRemainingSeconds: estimate,
        watts: watts
      )
    }

    func startObserving(_ onChange: @escaping @MainActor () -> Void) {
      stopObserving()
      let box = PowerSourceCallbackBox()
      box.onChange = onChange
      callbackBox = box

      let contextPointer = Unmanaged.passUnretained(box).toOpaque()
      if let source = IOPSNotificationCreateRunLoopSource(powerSourceChanged, contextPointer)?
        .takeRetainedValue()
      {
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
      }

      // NSProcessInfoPowerStateDidChange is posted on a global dispatch queue; deliver on main.
      powerStateObserver = NotificationCenter.default.addObserver(
        forName: .NSProcessInfoPowerStateDidChange,
        object: ProcessInfo.processInfo,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.handlePowerStateChange()
        }
      }
      NSWorkspace.shared.notificationCenter.addObserver(
        self,
        selector: #selector(workspaceDidWake),
        name: NSWorkspace.didWakeNotification,
        object: nil
      )
      isObserving = true
    }

    func stopObserving() {
      isObserving = false
      if let source = runLoopSource {
        runLoopSource = nil
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopSourceInvalidate(source)
      }
      callbackBox?.onChange = nil
      callbackBox = nil
      if let observer = powerStateObserver {
        NotificationCenter.default.removeObserver(observer)
        powerStateObserver = nil
      }
      NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func workspaceDidWake() {
      handlePowerStateChange()
    }

    private func handlePowerStateChange() {
      guard isObserving else { return }
      callbackBox?.onChange?()
    }

    private func readRawPowerSources() -> [RawPowerSource] {
      guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
        let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
      else {
        return []
      }
      return list.compactMap { item in
        guard
          let description = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue()
            as? [String: Any]
        else {
          return nil
        }
        return RawPowerSource(
          type: description[kIOPSTypeKey] as? String,
          powerSourceState: description[kIOPSPowerSourceStateKey] as? String,
          currentCapacity: description[kIOPSCurrentCapacityKey] as? Int,
          maxCapacity: description[kIOPSMaxCapacityKey] as? Int,
          isCharging: description[kIOPSIsChargingKey] as? Bool,
          isCharged: description[kIOPSIsChargedKey] as? Bool,
          timeToEmptyMinutes: description[kIOPSTimeToEmptyKey] as? Int,
          timeToFullChargeMinutes: description[kIOPSTimeToFullChargeKey] as? Int
        )
      }
    }

    private func readWatts() -> Double? {
      let service = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
      guard service != IO_OBJECT_NULL else { return nil }
      defer { IOObjectRelease(service) }

      guard let voltageMV = Self.readSignedInt64(service, key: "Voltage"), voltageMV > 0 else {
        return nil
      }
      let amperageMA =
        Self.readSignedInt64(service, key: "InstantAmperage")
        ?? Self.readSignedInt64(service, key: "Amperage")
      guard let amperageMA else { return nil }

      let watts = Double(voltageMV) * Double(amperageMA) / 1_000_000.0
      guard watts.isFinite, abs(watts) < 500 else { return nil }
      return watts == 0 ? 0.0 : watts
    }

    private static func readSignedInt64(_ service: io_service_t, key: String) -> Int64? {
      guard
        let value = IORegistryEntryCreateCFProperty(
          service, key as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue(),
        CFGetTypeID(value) == CFNumberGetTypeID(),
        let number = value as? NSNumber
      else {
        return nil
      }
      // AppleSmartBattery encodes negative discharge current as two's-complement 64-bit integers.
      return Int64(bitPattern: number.uint64Value)
    }
  }
#endif
