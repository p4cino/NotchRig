#if canImport(CoreAudio)
  import CoreAudio
  import Foundation
  import NotchPluginSDK

  extension MicMutePlugin {
    public convenience init() {
      #if os(macOS)
        self.init(
          control: CoreAudioMicrophone(),
          makeHotkeyRegistrar: { CarbonGlobalHotkeyRegistrar() }
        )
      #else
        self.init(control: CoreAudioMicrophone())
      #endif
    }
  }

  /// Reads and writes the default input device through CoreAudio properties only.
  ///
  /// No capture API is used: opening an input stream would trigger the Microphone prompt, while
  /// the mute and volume properties need no permission.
  @MainActor
  final class CoreAudioMicrophone: MicrophoneControl {
    /// Per-channel elements to probe when the master element has no settable control.
    /// Interfaces with more channels are muted on these first ones only.
    static let channelElements: ClosedRange<AudioObjectPropertyElement> = 1...8

    /// Volumes replaced by zero on devices that have no mute switch, keyed by device UID.
    /// `AudioDeviceID` is recycled after a device disappears, so an ID-keyed memory restored a
    /// different device's level onto whatever device next received that ID.
    private var volumes = VolumeMuteMemory<String>()

    var state: MicrophoneState {
      guard let device = Self.defaultInputDevice(), let control = Self.control(of: device) else {
        return .unavailable
      }
      do {
        return try Self.isMuted(control, of: device) ? .muted : .live
      } catch {
        return .unavailable
      }
    }

    func setMuted(_ isMuted: Bool) throws {
      guard let device = Self.defaultInputDevice() else { throw MicrophoneError.unavailable }
      guard let control = Self.control(of: device) else { throw MicrophoneError.notSettable }
      switch control.kind {
      case .mute:
        for element in control.elements {
          try Self.set(device, kAudioDevicePropertyMute, element, to: UInt32(isMuted ? 1 : 0))
        }
      case .volume:
        // The loudest channel decides: `isMuted` reads a device as live while any channel is
        // audible, so a quiet first channel must not make this look already muted.
        var current: Float32 = 0
        for element in control.elements {
          let volume: Float32 = try Self.get(device, kAudioDevicePropertyVolumeScalar, element)
          current = max(current, volume)
        }
        let key = Self.uid(of: device) ?? String(device)
        guard let volume = volumes.volume(for: key, muting: isMuted, current: current) else {
          return
        }
        for element in control.elements {
          try Self.set(device, kAudioDevicePropertyVolumeScalar, element, to: volume)
        }
      }
    }

    func observe(_ onChange: @escaping @MainActor () -> Void) -> any MicrophoneObservation {
      CoreAudioObservation(onChange: onChange)
    }

    // MARK: Device discovery

    /// The device's persistent UID, which survives unplugging and reconnecting.
    static func uid(of device: AudioDeviceID) -> String? {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceUID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var uid: Unmanaged<CFString>?
      var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
      guard
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr,
        let uid
      else { return nil }
      return uid.takeRetainedValue() as String
    }

    static func defaultInputDevice() -> AudioDeviceID? {
      var address = propertyAddress(
        kAudioHardwarePropertyDefaultInputDevice,
        scope: kAudioObjectPropertyScopeGlobal,
        element: kAudioObjectPropertyElementMain)
      var device = AudioDeviceID(kAudioObjectUnknown)
      var size = UInt32(MemoryLayout<AudioDeviceID>.size)
      let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
      guard status == noErr, device != kAudioObjectUnknown else { return nil }
      return device
    }

    /// The control that mutes the device: its mute switch if it has one, otherwise its volume.
    static func control(of device: AudioDeviceID) -> Control? {
      let candidates: [(Control.Kind, AudioObjectPropertySelector)] = [
        (.mute, kAudioDevicePropertyMute), (.volume, kAudioDevicePropertyVolumeScalar),
      ]
      for (kind, selector) in candidates {
        let elements = settableElements(of: device, selector)
        if !elements.isEmpty {
          return Control(kind: kind, elements: elements)
        }
      }
      return nil
    }

    /// The master element if it is settable, otherwise the settable channel elements.
    private static func settableElements(
      of device: AudioDeviceID, _ selector: AudioObjectPropertySelector
    ) -> [AudioObjectPropertyElement] {
      if isSettable(device, selector, kAudioObjectPropertyElementMain) {
        return [kAudioObjectPropertyElementMain]
      }
      return channelElements.filter { isSettable(device, selector, $0) }
    }

    struct Control: Equatable {
      enum Kind: Equatable {
        case mute
        case volume
      }

      let kind: Kind
      let elements: [AudioObjectPropertyElement]
    }

    // MARK: Reading and writing

    /// Muted when every element is silent, so a partly muted device reads as live.
    private static func isMuted(_ control: Control, of device: AudioDeviceID)
      throws(MicrophoneError)
      -> Bool
    {
      for element in control.elements {
        switch control.kind {
        case .mute:
          let value: UInt32 = try get(device, kAudioDevicePropertyMute, element)
          if value == 0 { return false }
        case .volume:
          let value: Float32 = try get(device, kAudioDevicePropertyVolumeScalar, element)
          if value > 0 { return false }
        }
      }
      return true
    }

    private static func exists(
      _ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
      _ element: AudioObjectPropertyElement
    ) -> Bool {
      var address = inputAddress(selector, element)
      return AudioObjectHasProperty(device, &address)
    }

    private static func isSettable(
      _ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
      _ element: AudioObjectPropertyElement
    ) -> Bool {
      guard exists(device, selector, element) else { return false }
      var address = inputAddress(selector, element)
      var settable: DarwinBoolean = false
      guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr else {
        return false
      }
      return settable.boolValue
    }

    private static func get<Value: BitwiseCopyable & ExpressibleByIntegerLiteral>(
      _ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
      _ element: AudioObjectPropertyElement
    ) throws(MicrophoneError) -> Value {
      var address = inputAddress(selector, element)
      var value: Value = 0
      var size = UInt32(MemoryLayout<Value>.size)
      try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value))
      return value
    }

    private static func set<Value: BitwiseCopyable>(
      _ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
      _ element: AudioObjectPropertyElement, to value: Value
    ) throws(MicrophoneError) {
      var address = inputAddress(selector, element)
      var copy = value
      try check(
        AudioObjectSetPropertyData(
          device, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &copy))
    }

    private static func check(_ status: OSStatus) throws(MicrophoneError) {
      guard status == noErr else { throw .failed(status) }
    }

    fileprivate static func inputAddress(
      _ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement
    ) -> AudioObjectPropertyAddress {
      propertyAddress(selector, scope: kAudioDevicePropertyScopeInput, element: element)
    }
  }

  private func propertyAddress(
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope,
    element: AudioObjectPropertyElement
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
  }

  /// Listens to the system object for default-device changes and to the current device for mute
  /// and volume changes.
  ///
  /// CoreAudio delivers every callback on the main queue, where `cancel()` also runs. That makes
  /// the `isCancelled` check on arrival enough to keep a late callback from reaching the caller.
  @MainActor
  private final class CoreAudioObservation: MicrophoneObservation {
    private enum Source {
      case system
      case device
    }

    private struct Listener {
      let object: AudioObjectID
      let address: AudioObjectPropertyAddress
      /// Kept because CoreAudio removes a listener by the identity of its block.
      let block: AudioObjectPropertyListenerBlock
    }

    private var onChange: (@MainActor () -> Void)?
    private var systemListener: Listener?
    private var deviceListeners: [Listener] = []
    private var device: AudioDeviceID?
    private var isCancelled = false

    init(onChange: @escaping @MainActor () -> Void) {
      self.onChange = onChange
      systemListener = listen(
        to: AudioObjectID(kAudioObjectSystemObject),
        propertyAddress(
          kAudioHardwarePropertyDefaultInputDevice,
          scope: kAudioObjectPropertyScopeGlobal,
          element: kAudioObjectPropertyElementMain),
        source: .system)
      attachDevice(CoreAudioMicrophone.defaultInputDevice())
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      if let systemListener {
        remove(systemListener)
      }
      systemListener = nil
      for listener in deviceListeners {
        remove(listener)
      }
      deviceListeners = []
      device = nil
      onChange = nil
    }

    private func attachDevice(_ newDevice: AudioDeviceID?) {
      for listener in deviceListeners {
        remove(listener)
      }
      deviceListeners = []
      device = newDevice
      guard let newDevice else { return }

      let elements = [kAudioObjectPropertyElementMain] + Array(CoreAudioMicrophone.channelElements)
      for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
        for element in elements {
          let address = CoreAudioMicrophone.inputAddress(selector, element)
          guard let listener = listen(to: newDevice, address, source: .device) else { continue }
          deviceListeners.append(listener)
        }
      }
    }

    private func listen(
      to object: AudioObjectID, _ address: AudioObjectPropertyAddress, source: Source
    ) -> Listener? {
      var registered = address
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        // The listener queue is the main queue, so the main actor is the current executor.
        MainActor.assumeIsolated {
          self?.received(source)
        }
      }
      guard
        AudioObjectAddPropertyListenerBlock(object, &registered, DispatchQueue.main, block)
          == noErr
      else { return nil }
      return Listener(object: object, address: address, block: block)
    }

    private func remove(_ listener: Listener) {
      var address = listener.address
      // A device that vanished refuses removal, and then it cannot call back either.
      _ = AudioObjectRemovePropertyListenerBlock(
        listener.object, &address, DispatchQueue.main, listener.block)
    }

    private func received(_ source: Source) {
      guard !isCancelled else { return }
      if source == .system {
        let current = CoreAudioMicrophone.defaultInputDevice()
        // Only a real switch moves the listeners; other default-device notices change nothing.
        guard current != device else { return }
        attachDevice(current)
      }
      onChange?()
    }
  }
#endif
