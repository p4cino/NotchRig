#if canImport(CoreAudio)
  import AppKit
  import CallActivityCore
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

  /// Detects active microphone usage across input devices and audio processes via the shared
  /// `CallActivityCore` observer (with camera observation disabled and Notch Hub's own PID
  /// excluded). Requires **no microphone permission**.
  @MainActor
  final class CoreAudioCallActivityDetector: CallActivityDetector {
    private let source = SystemCallActivitySource(includeCamera: false)

    var isCallActive: Bool {
      source.snapshot.isMicrophoneInUse
    }

    func observe(_ onChange: @escaping @MainActor (Bool) -> Void) -> any EqualizerObservation {
      EqualizerCallActivityObservation(source: source, onChange: onChange)
    }
  }

  @MainActor
  private final class EqualizerCallActivityObservation: EqualizerObservation {
    private let source: SystemCallActivitySource
    private var observation: (any CallActivityObservation)?
    private var onChange: (@MainActor (Bool) -> Void)?
    private var lastReported: Bool
    private var isCancelled = false

    init(source: SystemCallActivitySource, onChange: @escaping @MainActor (Bool) -> Void) {
      self.source = source
      self.onChange = onChange
      lastReported = source.snapshot.isMicrophoneInUse
      observation = source.observe { [weak self] event in
        guard let self, !self.isCancelled else { return }
        switch event {
        case .hardwareChanged, .systemDidWake:
          self.report()
        case .systemWillSleep:
          break
        }
      }
      // Catch a transition between the initial read and listener registration.
      report()
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      observation?.cancel()
      observation = nil
      onChange = nil
    }

    private func report() {
      guard !isCancelled else { return }
      let active = source.snapshot.isMicrophoneInUse
      guard active != lastReported else { return }
      lastReported = active
      onChange?(active)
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
        AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main, block)
        == noErr
      {
        defaultBlock = block
      }
      attach(Self.defaultOutputDeviceID())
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
          AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main, defaultBlock
        )
      }
      defaultBlock = nil
      detachDevice()
      onChange = nil
    }

    private func defaultDeviceChanged() {
      guard !isCancelled else { return }
      let next = Self.defaultOutputDeviceID()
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
      if AudioObjectAddPropertyListenerBlock(next, &deviceAddress, DispatchQueue.main, block)
        == noErr
      {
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
      let isRunning = Self.isOutputRunning(device: device)
      guard isRunning != lastReported else { return }
      lastReported = isRunning
      onChange?(isRunning)
    }

    private static func defaultOutputDeviceID() -> AudioObjectID? {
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
    private static func isOutputRunning(device: AudioObjectID) -> Bool {
      guard device != kAudioObjectUnknown else { return false }
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var running: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else {
        return false
      }
      return running != 0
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
