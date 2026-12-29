#if os(macOS)
  import AppKit
  import AudioToolbox
  import CoreAudio
  import Foundation
  import IOKit
  import IOKit.graphics

  @MainActor
  private final class InterestCallbackBox {
    var onChange: (@MainActor () -> Void)?
  }

  private func backlightInterestCallback(
    refcon: UnsafeMutableRawPointer?,
    service: io_service_t,
    messageType: UInt32,
    messageArgument: UnsafeMutableRawPointer?
  ) {
    guard let refcon else { return }
    let box = Unmanaged<InterestCallbackBox>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated {
      box.onChange?()
    }
  }

  /// Public-API macOS hardware provider for volume (CoreAudio/AudioToolbox) and display brightness
  /// (IOKit `AppleARMBacklight` and `IODisplayConnect`). Uses zero private frameworks and requires
  /// zero privacy permissions.
  @MainActor
  final class MacSystemHUDProvider: NSObject, SystemHUDProvider {
    private struct AudioListenerRegistration {
      let objectID: AudioObjectID
      let address: AudioObjectPropertyAddress
      let block: AudioObjectPropertyListenerBlock
    }

    private var onReading: (@MainActor (SystemHUDReading) -> Void)?
    private var isObserving = false
    private var observationGeneration: UInt64 = 0

    private var currentOutputDeviceID: AudioObjectID = kAudioObjectUnknown
    private var systemListeners: [AudioListenerRegistration] = []
    private var deviceListeners: [AudioListenerRegistration] = []

    private var interestPort: IONotificationPortRef?
    private var interestRunLoopSource: CFRunLoopSource?
    private var backlightService: io_service_t = IO_OBJECT_NULL
    private var interestNotification: io_object_t = IO_OBJECT_NULL
    private var interestBox: InterestCallbackBox?

    isolated deinit {
      stopObserving()
    }

    func readAll() -> [SystemHUDChannel: ChannelState] {
      [
        .volume: readVolumeState(),
        .displayBrightness: readDisplayBrightness(),
        .keyboardBacklight: .unavailable(),
      ]
    }

    func startObserving(_ onReading: @escaping @MainActor (SystemHUDReading) -> Void) {
      stopObserving()
      self.onReading = onReading
      observationGeneration &+= 1
      isObserving = true

      registerDefaultOutputDeviceListener()
      attachOutputDeviceListeners(for: defaultOutputDeviceID())
      registerBacklightInterest()

      NotificationCenter.default.addObserver(
        self,
        selector: #selector(displayOrWakeDidChange),
        name: NSApplication.didChangeScreenParametersNotification,
        object: nil
      )
      NSWorkspace.shared.notificationCenter.addObserver(
        self,
        selector: #selector(displayOrWakeDidChange),
        name: NSWorkspace.didWakeNotification,
        object: nil
      )
    }

    func stopObserving() {
      isObserving = false
      observationGeneration &+= 1
      removeDeviceListeners()
      removeSystemListeners()
      currentOutputDeviceID = kAudioObjectUnknown
      tearDownBacklightInterest()
      NotificationCenter.default.removeObserver(self)
      NSWorkspace.shared.notificationCenter.removeObserver(self)
      onReading = nil
    }

    func setLevel(_ level: Double, for channel: SystemHUDChannel) -> Bool {
      let clamped = ChannelState.clamp(level)
      switch channel {
      case .volume:
        return setVolumeLevel(clamped)
      case .displayBrightness:
        return setDisplayBrightness(clamped)
      case .keyboardBacklight:
        return false
      }
    }

    func setMuted(_ muted: Bool, for channel: SystemHUDChannel) -> Bool {
      guard channel == .volume else { return false }
      return setVolumeMuted(muted)
    }

    // MARK: CoreAudio / AudioToolbox Volume

    private func defaultOutputDeviceID() -> AudioObjectID? {
      var deviceID: AudioObjectID = kAudioObjectUnknown
      var size = UInt32(MemoryLayout<AudioObjectID>.size)
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
      let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &size,
        &deviceID
      )
      guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
      return deviceID
    }

    private func volumeAddress(for deviceID: AudioObjectID) -> AudioObjectPropertyAddress? {
      let candidates = [
        AudioObjectPropertyAddress(
          mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
          mScope: kAudioObjectPropertyScopeOutput,
          mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
          mSelector: kAudioDevicePropertyVolumeScalar,
          mScope: kAudioObjectPropertyScopeOutput,
          mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
          mSelector: kAudioDevicePropertyVolumeScalar,
          mScope: kAudioObjectPropertyScopeOutput,
          mElement: 1
        ),
      ]
      return candidates.first { candidate in
        var address = candidate
        return AudioObjectHasProperty(deviceID, &address)
      }
    }

    private func muteAddress(for deviceID: AudioObjectID) -> AudioObjectPropertyAddress? {
      let candidates = [
        AudioObjectPropertyAddress(
          mSelector: kAudioDevicePropertyMute,
          mScope: kAudioObjectPropertyScopeOutput,
          mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
          mSelector: kAudioDevicePropertyMute,
          mScope: kAudioObjectPropertyScopeOutput,
          mElement: 1
        ),
      ]
      return candidates.first { candidate in
        var address = candidate
        return AudioObjectHasProperty(deviceID, &address)
      }
    }

    private func readVolumeState() -> ChannelState {
      guard
        let deviceID = defaultOutputDeviceID(),
        let volAddress = volumeAddress(for: deviceID),
        let volume = readFloat32(from: deviceID, address: volAddress)
      else {
        return .unavailable()
      }
      let muted: Bool
      if let muteAddr = muteAddress(for: deviceID),
        let muteValue = readUInt32(from: deviceID, address: muteAddr)
      {
        muted = muteValue != 0
      } else {
        muted = false
      }
      let writable = isPropertySettable(deviceID: deviceID, address: volAddress)
      return ChannelState(
        level: Double(volume),
        isMuted: muted,
        isAvailable: true,
        isWritable: writable
      )
    }

    private func setVolumeLevel(_ level: Double) -> Bool {
      guard
        let deviceID = defaultOutputDeviceID(),
        let volAddress = volumeAddress(for: deviceID),
        isPropertySettable(deviceID: deviceID, address: volAddress)
      else {
        return false
      }
      var value = Float32(level)
      var address = volAddress
      let status = AudioObjectSetPropertyData(
        deviceID,
        &address,
        0,
        nil,
        UInt32(MemoryLayout<Float32>.size),
        &value
      )
      guard status == noErr else { return false }
      if volAddress.mSelector == kAudioDevicePropertyVolumeScalar && volAddress.mElement == 1 {
        var rightChannel = AudioObjectPropertyAddress(
          mSelector: kAudioDevicePropertyVolumeScalar,
          mScope: kAudioObjectPropertyScopeOutput,
          mElement: 2
        )
        if AudioObjectHasProperty(deviceID, &rightChannel),
          isPropertySettable(deviceID: deviceID, address: rightChannel)
        {
          AudioObjectSetPropertyData(
            deviceID,
            &rightChannel,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &value
          )
        }
      }
      return true
    }

    private func setVolumeMuted(_ muted: Bool) -> Bool {
      guard
        let deviceID = defaultOutputDeviceID(),
        let muteAddr = muteAddress(for: deviceID),
        isPropertySettable(deviceID: deviceID, address: muteAddr)
      else {
        return false
      }
      var value: UInt32 = muted ? 1 : 0
      var address = muteAddr
      let status = AudioObjectSetPropertyData(
        deviceID,
        &address,
        0,
        nil,
        UInt32(MemoryLayout<UInt32>.size),
        &value
      )
      guard status == noErr else { return false }
      if muteAddr.mElement == 1 {
        var rightChannel = AudioObjectPropertyAddress(
          mSelector: kAudioDevicePropertyMute,
          mScope: kAudioObjectPropertyScopeOutput,
          mElement: 2
        )
        if AudioObjectHasProperty(deviceID, &rightChannel),
          isPropertySettable(deviceID: deviceID, address: rightChannel)
        {
          AudioObjectSetPropertyData(
            deviceID,
            &rightChannel,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &value
          )
        }
      }
      return true
    }

    private func readFloat32(
      from deviceID: AudioObjectID,
      address: AudioObjectPropertyAddress
    ) -> Float32? {
      var value: Float32 = 0
      var size = UInt32(MemoryLayout<Float32>.size)
      var mutableAddress = address
      let status = AudioObjectGetPropertyData(deviceID, &mutableAddress, 0, nil, &size, &value)
      return status == noErr ? value : nil
    }

    private func readUInt32(
      from deviceID: AudioObjectID,
      address: AudioObjectPropertyAddress
    ) -> UInt32? {
      var value: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      var mutableAddress = address
      let status = AudioObjectGetPropertyData(deviceID, &mutableAddress, 0, nil, &size, &value)
      return status == noErr ? value : nil
    }

    private func isPropertySettable(
      deviceID: AudioObjectID,
      address: AudioObjectPropertyAddress
    ) -> Bool {
      var settable: DarwinBoolean = false
      var mutableAddress = address
      let status = AudioObjectIsPropertySettable(deviceID, &mutableAddress, &settable)
      return status == noErr && settable.boolValue
    }

    private func registerDefaultOutputDeviceListener() {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
      let generation = observationGeneration
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        Task { @MainActor [weak self] in
          guard let self, self.isObserving, self.observationGeneration == generation else {
            return
          }
          self.handleDefaultOutputDeviceChanged()
        }
      }
      let objectID = AudioObjectID(kAudioObjectSystemObject)
      if AudioObjectAddPropertyListenerBlock(objectID, &address, DispatchQueue.main, block)
        == noErr
      {
        systemListeners.append(
          AudioListenerRegistration(objectID: objectID, address: address, block: block))
      }
    }

    private func handleDefaultOutputDeviceChanged() {
      let deviceID = defaultOutputDeviceID()
      guard (deviceID ?? kAudioObjectUnknown) != currentOutputDeviceID else { return }
      removeDeviceListeners()
      attachOutputDeviceListeners(for: deviceID)
      emitVolumeReading()
    }

    private func attachOutputDeviceListeners(for deviceID: AudioObjectID?) {
      guard let deviceID else {
        currentOutputDeviceID = kAudioObjectUnknown
        return
      }
      currentOutputDeviceID = deviceID

      let generation = observationGeneration
      let addresses = [volumeAddress(for: deviceID), muteAddress(for: deviceID)].compactMap { $0 }
      for var address in addresses {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
          Task { @MainActor [weak self] in
            guard let self, self.isObserving, self.observationGeneration == generation else {
              return
            }
            self.emitVolumeReading()
          }
        }
        if AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, block)
          == noErr
        {
          deviceListeners.append(
            AudioListenerRegistration(objectID: deviceID, address: address, block: block))
        }
      }
    }

    private func removeDeviceListeners() {
      removeListeners(&deviceListeners)
    }

    private func removeSystemListeners() {
      removeListeners(&systemListeners)
    }

    private func removeListeners(_ listeners: inout [AudioListenerRegistration]) {
      for registration in listeners {
        var address = registration.address
        AudioObjectRemovePropertyListenerBlock(
          registration.objectID,
          &address,
          DispatchQueue.main,
          registration.block
        )
      }
      listeners.removeAll()
    }

    private func emitVolumeReading() {
      let state = readVolumeState()
      onReading?(
        SystemHUDReading(
          channel: .volume,
          level: state.level,
          isMuted: state.isMuted,
          isAvailable: state.isAvailable,
          isWritable: state.isWritable
        ))
    }

    // MARK: IOKit Display Brightness

    private func readDisplayBrightness() -> ChannelState {
      if let level = readDisplayConnectBrightness() {
        return ChannelState(level: level, isMuted: false, isAvailable: true, isWritable: true)
      }
      if let level = readARMBacklightLevel() {
        return ChannelState(level: level, isMuted: false, isAvailable: true, isWritable: false)
      }
      return .unavailable()
    }

    private func readARMBacklightLevel() -> Double? {
      let service = IOServiceGetMatchingService(
        kIOMainPortDefault,
        IOServiceMatching("AppleARMBacklight")
      )
      guard service != IO_OBJECT_NULL else { return nil }
      defer { IOObjectRelease(service) }
      return readARMBacklightLevel(from: service)
    }

    private func readARMBacklightLevel(from service: io_service_t) -> Double? {
      guard
        let parameters = IORegistryEntryCreateCFProperty(
          service,
          kIODisplayParametersKey as CFString,
          kCFAllocatorDefault,
          0
        )?.takeRetainedValue() as? [String: Any],
        let brightness = parameters[kIODisplayBrightnessKey] as? [String: Any],
        let value = (brightness[kIODisplayValueKey] as? NSNumber)?.doubleValue,
        let min = (brightness[kIODisplayMinValueKey] as? NSNumber)?.doubleValue,
        let max = (brightness[kIODisplayMaxValueKey] as? NSNumber)?.doubleValue
      else {
        return nil
      }
      return SystemHUDMath.parseBacklightLevel(value: value, min: min, max: max)
    }

    private func readDisplayConnectBrightness() -> Double? {
      withDisplayConnectService { service in
        var value: Float = 0
        guard
          IODisplayGetFloatParameter(service, 0, kIODisplayBrightnessKey as CFString, &value)
            == kIOReturnSuccess
        else {
          return nil
        }
        return ChannelState.clamp(Double(value))
      }
    }

    private func setDisplayBrightness(_ level: Double) -> Bool {
      withDisplayConnectService { service in
        IODisplaySetFloatParameter(
          service, 0, kIODisplayBrightnessKey as CFString, Float(level)
        ) == kIOReturnSuccess ? true : nil
      } ?? false
    }

    private func withDisplayConnectService<T>(_ body: (io_service_t) -> T?) -> T? {
      var iterator: io_iterator_t = IO_OBJECT_NULL
      guard
        IOServiceGetMatchingServices(
          kIOMainPortDefault,
          IOServiceMatching("IODisplayConnect"),
          &iterator
        ) == kIOReturnSuccess,
        iterator != IO_OBJECT_NULL
      else {
        return nil
      }
      defer { IOObjectRelease(iterator) }

      // Bind each service to its own constant. A `defer` that read a variable reassigned at the
      // bottom of the loop would release the next service instead of the one just read, leaking
      // that handle and leaving a use-after-release when there is more than one display.
      while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
        defer { IOObjectRelease(service) }
        if let result = body(service) {
          return result
        }
      }
      return nil
    }

    private func registerBacklightInterest() {
      let service = IOServiceGetMatchingService(
        kIOMainPortDefault,
        IOServiceMatching("AppleARMBacklight")
      )
      guard service != IO_OBJECT_NULL else { return }

      guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
        IOObjectRelease(service)
        return
      }
      guard let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else {
        IONotificationPortDestroy(port)
        IOObjectRelease(service)
        return
      }

      let box = InterestCallbackBox()
      box.onChange = { [weak self] in
        guard let self, self.isObserving else { return }
        self.emitBrightnessReading()
      }

      var notification: io_object_t = IO_OBJECT_NULL
      let status = IOServiceAddInterestNotification(
        port,
        service,
        kIOGeneralInterest,
        backlightInterestCallback,
        Unmanaged.passUnretained(box).toOpaque(),
        &notification
      )
      guard status == kIOReturnSuccess else {
        IONotificationPortDestroy(port)
        IOObjectRelease(service)
        return
      }

      CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
      interestPort = port
      interestRunLoopSource = source
      backlightService = service
      interestNotification = notification
      interestBox = box
    }

    private func tearDownBacklightInterest() {
      if let source = interestRunLoopSource {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        interestRunLoopSource = nil
      }
      if interestNotification != IO_OBJECT_NULL {
        IOObjectRelease(interestNotification)
        interestNotification = IO_OBJECT_NULL
      }
      if backlightService != IO_OBJECT_NULL {
        IOObjectRelease(backlightService)
        backlightService = IO_OBJECT_NULL
      }
      if let port = interestPort {
        IONotificationPortDestroy(port)
        interestPort = nil
      }
      interestBox?.onChange = nil
      interestBox = nil
    }

    private func emitBrightnessReading() {
      let state = readDisplayBrightness()
      onReading?(
        SystemHUDReading(
          channel: .displayBrightness,
          level: state.level,
          isMuted: false,
          isAvailable: state.isAvailable,
          isWritable: state.isWritable
        ))
    }

    @objc private func displayOrWakeDidChange() {
      guard isObserving else { return }
      if backlightService == IO_OBJECT_NULL {
        registerBacklightInterest()
      }
      emitBrightnessReading()
    }
  }
#endif
