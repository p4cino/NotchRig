#if canImport(CoreAudio)
  import CoreAudio
  import Foundation

  extension AudioOutputPlugin {
    public convenience init() {
      self.init(provider: CoreAudioOutputProvider())
    }
  }

  /// Lists the output devices and switches the default output through CoreAudio properties.
  ///
  /// Only device properties are read and written. No audio stream is opened, so none of this needs
  /// a permission.
  @MainActor
  final class CoreAudioOutputProvider: AudioOutputProvider {
    func readState() -> AudioOutputState {
      let devices = Self.outputDevices().map(\.device).sorted {
        ($0.name, $0.id) < ($1.name, $1.id)
      }
      let defaultID = Self.defaultOutputDeviceID().flatMap { Self.uid(of: $0) }
      return AudioOutputState(
        devices: devices, defaultID: devices.contains { $0.id == defaultID } ? defaultID : nil)
    }

    func setDefaultOutput(_ id: String) throws(AudioOutputError) {
      // The device may have vanished since it was listed, so the UID is resolved again.
      guard let target = Self.outputDevices().first(where: { $0.device.id == id }) else {
        throw .deviceNotFound
      }
      // Both: the default output plays music, the system output plays alerts and sound effects.
      for (selector, isRequired) in [
        (kAudioHardwarePropertyDefaultOutputDevice, true),
        (kAudioHardwarePropertyDefaultSystemOutputDevice, false),
      ] {
        var address = Self.address(selector)
        var deviceID = target.deviceID
        let status = AudioObjectSetPropertyData(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
          UInt32(MemoryLayout<AudioDeviceID>.size), &deviceID)
        // Only the default output decides whether the switch worked. Alerts staying on the old
        // device is not worth reporting an error for a switch that already happened.
        if status != noErr && isRequired { throw .failed(status) }
      }
    }

    func observe(_ onChange: @escaping @MainActor () -> Void) -> any AudioOutputObservation {
      CoreAudioOutputObservation(onChange: onChange)
    }

    // MARK: Device discovery

    struct Entry {
      let deviceID: AudioDeviceID
      let device: AudioOutputDevice
    }

    /// Devices with output streams, minus hidden ones and Notch Hub's own private devices.
    static func outputDevices() -> [Entry] {
      allDeviceIDs().compactMap { deviceID in
        guard hasOutputStreams(deviceID), let uid = uid(of: deviceID) else { return nil }
        let hidden: UInt32 = (try? value(deviceID, kAudioDevicePropertyIsHidden)) ?? 0
        let isHidden = hidden != 0
        guard AudioOutputDevice.isListable(uid: uid, isHidden: isHidden) else { return nil }
        let transportType = (try? value(deviceID, kAudioDevicePropertyTransportType) as UInt32) ?? 0
        return Entry(
          deviceID: deviceID,
          device: AudioOutputDevice(
            id: uid, name: name(of: deviceID) ?? uid,
            transport: AudioOutputTransport(transportType: transportType)))
      }
    }

    static func defaultOutputDeviceID() -> AudioDeviceID? {
      guard
        let device: AudioDeviceID = try? value(
          AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice),
        device != kAudioObjectUnknown
      else { return nil }
      return device
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
      var address = address(kAudioHardwarePropertyDevices)
      let system = AudioObjectID(kAudioObjectSystemObject)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0
      else { return [] }
      var devices = [AudioDeviceID](
        repeating: AudioDeviceID(kAudioObjectUnknown),
        count: Int(size) / MemoryLayout<AudioDeviceID>.size)
      guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr
      else { return [] }
      return Array(devices.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size))
    }

    private static func hasOutputStreams(_ device: AudioDeviceID) -> Bool {
      var address = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
      var size: UInt32 = 0
      return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func uid(of device: AudioDeviceID) -> String? {
      string(device, kAudioDevicePropertyDeviceUID)
    }

    private static func name(of device: AudioDeviceID) -> String? {
      string(device, kAudioObjectPropertyName)
    }

    // MARK: Reading properties

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector)
      -> String?
    {
      var address = address(selector)
      // CoreAudio hands over a retained CFString.
      var reference: Unmanaged<CFString>?
      var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
      let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &reference)
      guard status == noErr, let reference else { return nil }
      return reference.takeRetainedValue() as String
    }

    private static func value<Value: BitwiseCopyable & ExpressibleByIntegerLiteral>(
      _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
    ) throws(AudioOutputError) -> Value {
      var address = address(selector)
      var result: Value = 0
      var size = UInt32(MemoryLayout<Value>.size)
      let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result)
      guard status == noErr else { throw .failed(status) }
      return result
    }

    static func address(
      _ selector: AudioObjectPropertySelector,
      scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
      AudioObjectPropertyAddress(
        mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
  }

  /// Listens to the system object for changes of the device list and of the default output.
  ///
  /// CoreAudio delivers every callback on the main queue, where `cancel()` also runs. That makes
  /// the `isCancelled` check on arrival enough to keep a late callback from reaching the caller.
  @MainActor
  private final class CoreAudioOutputObservation: AudioOutputObservation {
    private struct Listener {
      let address: AudioObjectPropertyAddress
      /// Kept because CoreAudio removes a listener by the identity of its block.
      let block: AudioObjectPropertyListenerBlock
    }

    private var onChange: (@MainActor () -> Void)?
    private var listeners: [Listener] = []
    private var isCancelled = false

    init(onChange: @escaping @MainActor () -> Void) {
      self.onChange = onChange
      for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
        if let listener = listen(CoreAudioOutputProvider.address(selector)) {
          listeners.append(listener)
        }
      }
    }

    /// Releasing the observation without cancelling it must not leave listeners behind.
    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      for listener in listeners {
        var address = listener.address
        _ = AudioObjectRemovePropertyListenerBlock(
          AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener.block)
      }
      listeners = []
      onChange = nil
    }

    private func listen(_ address: AudioObjectPropertyAddress) -> Listener? {
      var registered = address
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        // The listener queue is the main queue, so the main actor is the current executor.
        MainActor.assumeIsolated {
          self?.received()
        }
      }
      guard
        AudioObjectAddPropertyListenerBlock(
          AudioObjectID(kAudioObjectSystemObject), &registered, DispatchQueue.main, block)
          == noErr
      else { return nil }
      return Listener(address: address, block: block)
    }

    private func received() {
      guard !isCancelled else { return }
      onChange?()
    }
  }
#endif
