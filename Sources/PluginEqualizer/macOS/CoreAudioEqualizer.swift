#if canImport(CoreAudio)
  import AppKit
  import CoreAudio
  import Foundation
  import NotchPluginSDK
  import PluginMediaCore

  extension EqualizerPlugin {
    public convenience init(media: MediaCoordinator) {
      self.init(media: media, services: .live, clock: .system)
    }
  }

  extension EqualizerServices {
    static var liveBuildIdentity: String {
      let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
      let attributes = Bundle.main.executableURL.flatMap {
        try? FileManager.default.attributesOfItem(atPath: $0.path)
      }
      let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
      return "\(version)/\(size)/\(Int(modified))"
    }

    @MainActor static var live: EqualizerServices {
      EqualizerServices(
        makeBackend: { CoreAudioEqualizerTap() },
        access: CoreAudioEqualizerCaptureAccess(),
        calls: CoreAudioCallActivityDetector(),
        routes: CoreAudioEqualizerRouteObserver(),
        excludedProcesses: NotificationExcludedProcessObserver(),
        outputActivity: CoreAudioEqualizerOutputActivityObserver(),
        open: { NSWorkspace.shared.open($0) },
        buildIdentity: Self.liveBuildIdentity
      )
    }
  }

  // MARK: Global EQ Tap Backend

  /// Private global Core Audio Process Tap using `.mutedWhenTapped` and excluding Notch Hub's own
  /// process so EQ output is never re-captured in a feedback loop.
  final class CoreAudioEqualizerTap: EqualizerTapBackend {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapUUID: UUID?
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var tapBufferCount = 1

    func createGlobalTapExcludingSelf(additionalExcludedProcessObjectIDs: [UInt32])
      throws(EqualizerError)
    {
      // Fail closed if our own process object ID cannot be resolved: an empty exclude list on a
      // `.mutedWhenTapped` global tap would cause an instant full-scale feedback howl.
      guard let selfObjectID = Self.currentProcessObjectID() else {
        throw .selfProcessUnavailable
      }
      // Exclude any process currently re-routed by `PluginPerAppAudio` so those apps are not
      // emitted twice (once EQ'd at full level, once attenuated/muted by Per-App Audio).
      let excluded = Array(
        Set([selfObjectID] + additionalExcludedProcessObjectIDs.map { AudioObjectID($0) })
      ).sorted()
      let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
      let uuid = UUID()
      description.uuid = uuid
      description.name = "Notch Hub Equalizer"
      description.muteBehavior = .mutedWhenTapped
      description.isPrivate = true
      var id = AudioObjectID(kAudioObjectUnknown)
      let status = AudioHardwareCreateProcessTap(description, &id)
      guard status == noErr, id != kAudioObjectUnknown else {
        throw .createTapFailed(status)
      }
      tapID = id
      tapUUID = uuid
    }

    func readFormat() throws(EqualizerError) -> EqualizerTapFormat {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioTapPropertyFormat,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var format = AudioStreamBasicDescription()
      var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
      let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
      guard status == noErr else { throw .formatUnavailable(status) }
      let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
      guard format.mFormatID == kAudioFormatLinearPCM, isFloat, format.mBitsPerChannel == 32,
        format.mChannelsPerFrame > 0
      else { throw .unsupportedFormat }
      let isInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
      tapBufferCount = isInterleaved ? 1 : Int(format.mChannelsPerFrame)
      return EqualizerTapFormat(
        sampleRate: format.mSampleRate, channelCount: Int(format.mChannelsPerFrame))
    }

    func createAggregateDevice() throws(EqualizerError) {
      guard let output = Self.defaultOutputDevice(), let tapUUID else {
        throw .noOutputDevice
      }
      // Never add a duplex or composite output device to an aggregate: doing so switches on its
      // microphone stream without consent (AirPods, USB headsets) or hides an input stream.
      // Because `.mutedWhenTapped` requires a safe output sub-device, fail cleanly.
      guard !output.hasInputStreams else {
        throw .unsupportedOutputDevice
      }
      let description: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Notch Hub Equalizer",
        kAudioAggregateDeviceUIDKey: EqualizerNaming.aggregateUIDPrefix + UUID().uuidString,
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceIsStackedKey: false,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceMainSubDeviceKey: output.uid,
        kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
        kAudioAggregateDeviceTapListKey: [
          [
            kAudioSubTapDriftCompensationKey: true,
            kAudioSubTapUIDKey: tapUUID.uuidString,
          ]
        ],
      ]
      var id = AudioObjectID(kAudioObjectUnknown)
      let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
      guard status == noErr, id != kAudioObjectUnknown else {
        throw .createAggregateFailed(status)
      }
      aggregateID = id
    }

    func startIO(dsp: EqualizerDSPState) throws(EqualizerError) {
      var procID: AudioDeviceIOProcID?
      let created = AudioDeviceCreateIOProcIDWithBlock(
        &procID, aggregateID, nil,
        Self.makeIOBlock(dsp: dsp, tapBufferCount: tapBufferCount))
      guard created == noErr, let procID else { throw .startFailed(created) }
      ioProcID = procID
      let started = AudioDeviceStart(aggregateID, procID)
      guard started == noErr else { throw .startFailed(started) }
    }

    func stopIO() {
      guard let procID = ioProcID else { return }
      ioProcID = nil
      AudioDeviceStop(aggregateID, procID)
      AudioDeviceDestroyIOProcID(aggregateID, procID)
    }

    func destroyAggregateDevice() {
      guard aggregateID != kAudioObjectUnknown else { return }
      AudioHardwareDestroyAggregateDevice(aggregateID)
      aggregateID = AudioObjectID(kAudioObjectUnknown)
    }

    func destroyTap() {
      guard tapID != kAudioObjectUnknown else { return }
      AudioHardwareDestroyProcessTap(tapID)
      tapID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Built outside any actor so Swift 6 never attaches a `@MainActor` executor check to the
    /// Core Audio real-time IO thread. Zero allocations, zero locks, zero Obj-C, zero concurrency.
    private nonisolated static func makeIOBlock(
      dsp: EqualizerDSPState,
      tapBufferCount: Int
    ) -> AudioDeviceIOBlock {
      { _, inputData, _, outputData, _ in
        let inputList = UnsafeMutableAudioBufferListPointer(
          UnsafeMutablePointer(mutating: inputData))
        let outputList = UnsafeMutableAudioBufferListPointer(outputData)
        dsp.process(
          inputBufferCount: inputList.count,
          trailingTapCount: tapBufferCount,
          inputAt: { index in
            let buffer = inputList[index]
            let channels = Int(buffer.mNumberChannels)
            guard let data = buffer.mData, channels > 0 else {
              return EqualizerBufferView(
                samples: UnsafeBufferPointer(start: nil, count: 0), channels: 0)
            }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            return EqualizerBufferView(
              samples: UnsafeBufferPointer(
                start: data.assumingMemoryBound(to: Float.self), count: count),
              channels: channels)
          },
          outputBufferCount: outputList.count,
          outputAt: { index in
            let buffer = outputList[index]
            let channels = Int(buffer.mNumberChannels)
            guard let data = buffer.mData, channels > 0 else {
              return EqualizerMutableBufferView(
                samples: UnsafeMutableBufferPointer(start: nil, count: 0), channels: 0)
            }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            return EqualizerMutableBufferView(
              samples: UnsafeMutableBufferPointer(
                start: data.assumingMemoryBound(to: Float.self), count: count),
              channels: channels)
          })
      }
    }

    private static func currentProcessObjectID() -> AudioObjectID? {
      var pid = ProcessInfo.processInfo.processIdentifier
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var objectID = AudioObjectID(kAudioObjectUnknown)
      var size = UInt32(MemoryLayout<AudioObjectID>.size)
      let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        UInt32(MemoryLayout<pid_t>.size),
        &pid,
        &size,
        &objectID
      )
      guard status == noErr, objectID != kAudioObjectUnknown else { return nil }
      return objectID
    }

    private struct OutputDevice {
      let uid: String
      let hasInputStreams: Bool
    }

    private static func defaultOutputDevice() -> OutputDevice? {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var device = AudioObjectID(kAudioObjectUnknown)
      var size = UInt32(MemoryLayout<AudioObjectID>.size)
      guard
        AudioObjectGetPropertyData(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
        device != kAudioObjectUnknown
      else { return nil }

      address.mSelector = kAudioDevicePropertyDeviceUID
      var uid: Unmanaged<CFString>?
      size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
      guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid
      else { return nil }

      address.mSelector = kAudioDevicePropertyStreams
      address.mScope = kAudioObjectPropertyScopeInput
      var streamsSize: UInt32 = 0
      let hasInputs =
        AudioObjectGetPropertyDataSize(device, &address, 0, nil, &streamsSize) != noErr
        || streamsSize > 0

      address.mSelector = kAudioDevicePropertyTransportType
      address.mScope = kAudioObjectPropertyScopeGlobal
      var transport: UInt32 = 0
      var transportSize = UInt32(MemoryLayout<UInt32>.size)
      let isComposite =
        AudioObjectGetPropertyData(device, &address, 0, nil, &transportSize, &transport) != noErr
        || transport == kAudioDeviceTransportTypeAggregate
        || transport == kAudioDeviceTransportTypeVirtual

      return OutputDevice(
        uid: uid.takeRetainedValue() as String, hasInputStreams: hasInputs || isComposite)
    }
  }

  // MARK: Permission Probe

  /// Runs a short-lived `.unmuted` global tap probe on a dedicated serial queue to trigger the
  /// macOS System Audio Recording prompt without briefly muting system audio. An empty exclude list
  /// is safe here because the tap is `.unmuted`, runs no IO proc, and is destroyed immediately.
  struct CoreAudioEqualizerCaptureAccess: EqualizerCaptureAccess {
    private static let queue = DispatchQueue(
      label: "dev.notchhub.equalizer.probe", qos: .userInitiated)

    func promptForAccess() async -> Bool {
      await withCheckedContinuation { continuation in
        Self.queue.async {
          let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
          description.uuid = UUID()
          description.name = "Notch Hub Equalizer Probe"
          description.muteBehavior = .unmuted
          description.isPrivate = true
          var tapID = AudioObjectID(kAudioObjectUnknown)
          let status = AudioHardwareCreateProcessTap(description, &tapID)
          if status == noErr, tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            continuation.resume(returning: true)
          } else {
            continuation.resume(returning: false)
          }
        }
      }
    }
  }

  // MARK: Active Call Detector (No Microphone Permission)

  /// Detects active microphone usage on the default input device by observing Core Audio
  /// `kAudioDevicePropertyDeviceIsRunningSomewhere` (scoped to input) and input stream
  /// `kAudioStreamPropertyIsActive` (to avoid false positives on duplex headsets playing output).
  ///
  /// Note: any active microphone consumer (voice/video call, dictation, Voice Memos) triggers
  /// bypass, and activity on a non-default input device is not observed.
  @MainActor
  final class CoreAudioCallActivityDetector: CallActivityDetector {
    var isCallActive: Bool {
      guard let device = Self.defaultInputDevice() else { return false }
      return Self.isInputActive(device: device)
    }

    func observe(_ onChange: @escaping @MainActor (Bool) -> Void) -> any EqualizerObservation {
      CallActivityObservation(onChange: onChange)
    }

    fileprivate static func defaultInputDevice() -> AudioObjectID? {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var device = AudioObjectID(kAudioObjectUnknown)
      var size = UInt32(MemoryLayout<AudioObjectID>.size)
      guard
        AudioObjectGetPropertyData(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
        device != kAudioObjectUnknown
      else { return nil }
      return device
    }

    fileprivate static func defaultOutputDeviceID() -> AudioObjectID? {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var device = AudioObjectID(kAudioObjectUnknown)
      var size = UInt32(MemoryLayout<AudioObjectID>.size)
      guard
        AudioObjectGetPropertyData(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
        device != kAudioObjectUnknown
      else { return nil }
      return device
    }

    /// Whether the device is playing anything, across all of its output streams.
    fileprivate static func isOutputRunning(device: AudioObjectID) -> Bool {
      guard device != kAudioObjectUnknown else { return false }
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var running: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      guard
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr
      else { return false }
      return running != 0
    }

    fileprivate static func inputStreams(of device: AudioObjectID) -> [AudioObjectID] {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreams,
        mScope: kAudioObjectPropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0
      else { return [] }
      let count = Int(size) / MemoryLayout<AudioObjectID>.size
      var streams = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
      let status = streams.withUnsafeMutableBytes { buffer in
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, buffer.baseAddress!)
      }
      guard status == noErr else { return [] }
      return streams.filter { $0 != kAudioObjectUnknown }
    }

    fileprivate static func hasOutputStreams(device: AudioObjectID) -> Bool {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreams,
        mScope: kAudioObjectPropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else {
        return false
      }
      return size > 0
    }

    fileprivate static func isInputActive(device: AudioObjectID) -> Bool {
      var runningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain)
      var running: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      if AudioObjectHasProperty(device, &runningAddress),
        AudioObjectGetPropertyData(device, &runningAddress, 0, nil, &size, &running) == noErr
      {
        guard running != 0 else { return false }
      } else {
        // Fallback to global scope only when the device has no output streams.
        guard !hasOutputStreams(device: device) else { return false }
        runningAddress.mScope = kAudioObjectPropertyScopeGlobal
        size = UInt32(MemoryLayout<UInt32>.size)
        guard
          AudioObjectGetPropertyData(device, &runningAddress, 0, nil, &size, &running) == noErr,
          running != 0
        else { return false }
      }

      // On duplex devices, verify at least one input stream is actually active so music playback
      // on headphones never triggers a false call bypass.
      if hasOutputStreams(device: device) {
        let streams = inputStreams(of: device)
        if !streams.isEmpty {
          var activeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyIsActive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
          var readable = false
          for stream in streams {
            var active: UInt32 = 0
            var activeSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(stream, &activeAddress, 0, nil, &activeSize, &active)
              == noErr
            {
              readable = true
              if active != 0 { return true }
            }
          }
          if readable { return false }
        }
      }
      return true
    }
  }

  @MainActor
  private final class CallActivityObservation: EqualizerObservation {
    private struct Listener {
      let object: AudioObjectID
      let address: AudioObjectPropertyAddress
      let block: AudioObjectPropertyListenerBlock
    }

    private var onChange: (@MainActor (Bool) -> Void)?
    private var defaultInputListener: Listener?
    private var deviceListeners: [Listener] = []
    private var currentDevice: AudioObjectID?
    private var lastReported: Bool?
    private var isCancelled = false

    init(onChange: @escaping @MainActor (Bool) -> Void) {
      self.onChange = onChange
      let address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      defaultInputListener = listen(
        to: AudioObjectID(kAudioObjectSystemObject), address: address, isDefaultSwitch: true)
      attach(device: CoreAudioCallActivityDetector.defaultInputDevice())
      lastReported =
        currentDevice.map(CoreAudioCallActivityDetector.isInputActive(device:)) ?? false
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      if let defaultInputListener {
        remove(defaultInputListener)
      }
      defaultInputListener = nil
      for listener in deviceListeners {
        remove(listener)
      }
      deviceListeners.removeAll()
      currentDevice = nil
      onChange = nil
    }

    private func attach(device: AudioObjectID?) {
      for listener in deviceListeners {
        remove(listener)
      }
      deviceListeners.removeAll()
      currentDevice = device
      guard let device else { return }

      var inputRunning = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain)
      if AudioObjectHasProperty(device, &inputRunning),
        let listener = listen(to: device, address: inputRunning, isDefaultSwitch: false)
      {
        deviceListeners.append(listener)
      } else if !CoreAudioCallActivityDetector.hasOutputStreams(device: device) {
        let globalRunning = AudioObjectPropertyAddress(
          mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
          mScope: kAudioObjectPropertyScopeGlobal,
          mElement: kAudioObjectPropertyElementMain)
        if let listener = listen(to: device, address: globalRunning, isDefaultSwitch: false) {
          deviceListeners.append(listener)
        }
      }

      if CoreAudioCallActivityDetector.hasOutputStreams(device: device) {
        let activeAddress = AudioObjectPropertyAddress(
          mSelector: kAudioStreamPropertyIsActive,
          mScope: kAudioObjectPropertyScopeGlobal,
          mElement: kAudioObjectPropertyElementMain)
        for stream in CoreAudioCallActivityDetector.inputStreams(of: device) {
          if let listener = listen(to: stream, address: activeAddress, isDefaultSwitch: false) {
            deviceListeners.append(listener)
          }
        }
      }
    }

    private func listen(
      to object: AudioObjectID, address: AudioObjectPropertyAddress, isDefaultSwitch: Bool
    ) -> Listener? {
      var registered = address
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.handleEvent(isDefaultSwitch: isDefaultSwitch)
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
      _ = AudioObjectRemovePropertyListenerBlock(
        listener.object, &address, DispatchQueue.main, listener.block)
    }

    private func handleEvent(isDefaultSwitch: Bool) {
      guard !isCancelled else { return }
      if isDefaultSwitch {
        let nextDevice = CoreAudioCallActivityDetector.defaultInputDevice()
        if nextDevice != currentDevice {
          attach(device: nextDevice)
        }
      }
      let active = currentDevice.map(CoreAudioCallActivityDetector.isInputActive(device:)) ?? false
      if active != lastReported {
        lastReported = active
        onChange?(active)
      }
    }
  }

  // MARK: Route Observer

  @MainActor
  final class CoreAudioEqualizerRouteObserver: EqualizerRouteObserver {
    func observe(_ onChange: @escaping @MainActor () -> Void) -> any EqualizerObservation {
      EqualizerDefaultOutputObservation(onChange: onChange)
    }
  }

  @MainActor
  private final class EqualizerDefaultOutputObservation: EqualizerObservation {
    private var onChange: (@MainActor () -> Void)?
    private var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    private var block: AudioObjectPropertyListenerBlock?
    private var isCancelled = false

    init(onChange: @escaping @MainActor () -> Void) {
      self.onChange = onChange
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.received()
        }
      }
      if AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block) == noErr
      {
        self.block = block
      }
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      if let block {
        _ = AudioObjectRemovePropertyListenerBlock(
          AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
      }
      block = nil
      onChange = nil
    }

    private func received() {
      guard !isCancelled else { return }
      onChange?()
    }
  }

  // MARK: Output Activity Observer

  /// Watches whether the default output device is running anything, so the tap is torn down while
  /// the Mac is silent. Follows the default device and re-reads after every route change.
  @MainActor
  final class CoreAudioEqualizerOutputActivityObserver: EqualizerOutputActivityObserver {
    func observe(_ onChange: @escaping @MainActor (Bool) -> Void) -> any EqualizerObservation {
      OutputActivityObservation(onChange: onChange)
    }
  }

  @MainActor
  private final class OutputActivityObservation: EqualizerObservation {
    private var onChange: (@MainActor (Bool) -> Void)?
    private var defaultAddress = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    private var defaultBlock: AudioObjectPropertyListenerBlock?
    private var device: AudioObjectID = kAudioObjectUnknown
    private var deviceAddress = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    private var deviceBlock: AudioObjectPropertyListenerBlock?
    private var lastReported: Bool?
    private var isCancelled = false

    init(onChange: @escaping @MainActor (Bool) -> Void) {
      self.onChange = onChange
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.defaultDeviceChanged()
        }
      }
      if AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main, block) == noErr
      {
        defaultBlock = block
      }
      attach(CoreAudioCallActivityDetector.defaultOutputDeviceID())
      report()
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      if let defaultBlock {
        _ = AudioObjectRemovePropertyListenerBlock(
          AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main, defaultBlock)
      }
      defaultBlock = nil
      detachDevice()
      onChange = nil
    }

    private func defaultDeviceChanged() {
      guard !isCancelled else { return }
      let next = CoreAudioCallActivityDetector.defaultOutputDeviceID()
      if next != device {
        attach(next)
      }
      report()
    }

    private func attach(_ next: AudioObjectID?) {
      detachDevice()
      guard let next, next != kAudioObjectUnknown else { return }
      device = next
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.report()
        }
      }
      if AudioObjectAddPropertyListenerBlock(next, &deviceAddress, DispatchQueue.main, block) == noErr {
        deviceBlock = block
      }
    }

    private func detachDevice() {
      if let deviceBlock, device != kAudioObjectUnknown {
        _ = AudioObjectRemovePropertyListenerBlock(
          device, &deviceAddress, DispatchQueue.main, deviceBlock)
      }
      deviceBlock = nil
      device = kAudioObjectUnknown
    }

    private func report() {
      guard !isCancelled else { return }
      let isRunning = CoreAudioCallActivityDetector.isOutputRunning(device: device)
      guard isRunning != lastReported else { return }
      lastReported = isRunning
      onChange?(isRunning)
    }
  }

  // MARK: Per-App Audio Coexistence

  /// Receives process object IDs currently tapped by `PluginPerAppAudio` in the same app process
  /// via shared `NotificationCenter` contract (plugins cannot import each other).
  @MainActor
  final class NotificationExcludedProcessObserver: EqualizerExcludedProcessObserver {
    func observe(_ onChange: @escaping @MainActor (Set<UInt32>) -> Void)
      -> any EqualizerObservation
    {
      ExcludedProcessNotificationObservation(onChange: onChange)
    }
  }

  @MainActor
  private final class ExcludedProcessNotificationObservation: EqualizerObservation {
    private var token: (any NSObjectProtocol)?
    private var onChange: (@MainActor (Set<UInt32>) -> Void)?
    private var isCancelled = false

    init(onChange: @escaping @MainActor (Set<UInt32>) -> Void) {
      self.onChange = onChange
      token = NotificationCenter.default.addObserver(
        forName: AudioTapExclusionChannel.changedNotification,
        object: nil,
        queue: .main
      ) { [weak self] notification in
        let ids = AudioTapExclusionChannel.objectIDs(from: notification.userInfo)
        MainActor.assumeIsolated {
          self?.received(ids)
        }
      }
      // Ask an already-active `PluginPerAppAudio` instance to publish its current tapped set once.
      NotificationCenter.default.post(
        name: AudioTapExclusionChannel.requestNotification, object: nil)
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      if let token {
        NotificationCenter.default.removeObserver(token)
      }
      token = nil
      onChange = nil
    }

    private func received(_ ids: Set<UInt32>) {
      guard !isCancelled else { return }
      onChange?(ids)
    }
  }
#endif
