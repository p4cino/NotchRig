#if canImport(CoreAudio)
  import AppKit
  import CoreAudio
  import Foundation
  import NotchPluginSDK

  extension PerAppAudioPlugin {
    public convenience init() {
      self.init(services: .live, clock: .system)
    }
  }

  extension PerAppAudioServices {
    static var liveBuildIdentity: String {
      let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
      let attributes = Bundle.main.executableURL.flatMap {
        try? FileManager.default.attributesOfItem(atPath: $0.path)
      }
      let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
      return "\(version)/\(size)/\(Int(modified))"
    }

    @MainActor static var live: PerAppAudioServices {
      PerAppAudioServices(
        makeBackend: { CoreAudioPerAppAudioTap() },
        access: CoreAudioPerAppCaptureAccess(),
        processes: CoreAudioProcessObserver(),
        routes: CoreAudioPerAppRouteObserver(),
        exclusions: NotificationPerAppAudioExclusionPublisher(),
        open: { NSWorkspace.shared.open($0) },
        buildIdentity: Self.liveBuildIdentity
      )
    }
  }

  // MARK: Per-App Tap Backend

  /// Private per-application Core Audio Process Tap using `.mutedWhenTapped` so processed audio
  /// flows from the tap buffers into the aggregate device's output sub-device.
  final class CoreAudioPerAppAudioTap: PerAppAudioTapBackend {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapUUID: UUID?
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var tapBufferCount = 1

    func createTap(processObjectIDs: [UInt32]) throws(PerAppAudioError) {
      let ids = processObjectIDs.map { AudioObjectID($0) }
      let description = CATapDescription(stereoMixdownOfProcesses: ids)
      let uuid = UUID()
      description.uuid = uuid
      description.name = "Notch Hub Per-App Audio"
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

    func readFormat() throws(PerAppAudioError) -> PerAppAudioTapFormat {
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
      return PerAppAudioTapFormat(
        sampleRate: format.mSampleRate, channelCount: Int(format.mChannelsPerFrame))
    }

    func createAggregateDevice() throws(PerAppAudioError) {
      guard let output = Self.defaultOutputDevice(), let tapUUID else {
        throw .noOutputDevice
      }
      // Never add a duplex or composite output device to an aggregate: doing so switches on its
      // microphone stream without consent (AirPods, USB headsets) or hides an input stream.
      // Because `.mutedWhenTapped` needs a safe output sub-device to forward audio, fail cleanly.
      guard !output.hasInputStreams else {
        throw .unsupportedOutputDevice
      }
      let description: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Notch Hub Per-App Audio",
        kAudioAggregateDeviceUIDKey: PerAppAudioNaming.aggregateUIDPrefix + UUID().uuidString,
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

    func startIO(gainState: PerAppAudioGainState) throws(PerAppAudioError) {
      var procID: AudioDeviceIOProcID?
      let created = AudioDeviceCreateIOProcIDWithBlock(
        &procID, aggregateID, nil,
        Self.makeIOBlock(gainState: gainState, tapBufferCount: tapBufferCount))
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
      gainState: PerAppAudioGainState,
      tapBufferCount: Int
    ) -> AudioDeviceIOBlock {
      { _, inputData, _, outputData, _ in
        let inputList = UnsafeMutableAudioBufferListPointer(
          UnsafeMutablePointer(mutating: inputData))
        let outputList = UnsafeMutableAudioBufferListPointer(outputData)
        PerAppAudioProcessor.process(
          gainState: gainState,
          inputBufferCount: inputList.count,
          trailingTapCount: tapBufferCount,
          inputAt: { index in
            let buffer = inputList[index]
            let channels = Int(buffer.mNumberChannels)
            guard let data = buffer.mData, channels > 0 else {
              return PerAppAudioBufferView(
                samples: UnsafeBufferPointer(start: nil, count: 0), channels: 0)
            }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            return PerAppAudioBufferView(
              samples: UnsafeBufferPointer(
                start: data.assumingMemoryBound(to: Float.self), count: count),
              channels: channels)
          },
          outputBufferCount: outputList.count,
          outputAt: { index in
            let buffer = outputList[index]
            let channels = Int(buffer.mNumberChannels)
            guard let data = buffer.mData, channels > 0 else {
              return PerAppAudioMutableBufferView(
                samples: UnsafeMutableBufferPointer(start: nil, count: 0), channels: 0)
            }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            return PerAppAudioMutableBufferView(
              samples: UnsafeMutableBufferPointer(
                start: data.assumingMemoryBound(to: Float.self), count: count),
              channels: channels)
          })
      }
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
  /// macOS System Audio Recording prompt without briefly muting any app. An empty exclude list is
  /// safe here because the tap is `.unmuted`, runs no IO proc, and is destroyed immediately.
  struct CoreAudioPerAppCaptureAccess: PerAppAudioCaptureAccess {
    private static let queue = DispatchQueue(
      label: "dev.notchhub.per-app-audio.probe", qos: .userInitiated)

    func promptForAccess() async -> Bool {
      await withCheckedContinuation { continuation in
        Self.queue.async {
          let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
          description.uuid = UUID()
          description.name = "Notch Hub Per-App Audio Probe"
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

  // MARK: Process Observer

  @MainActor
  final class CoreAudioProcessObserver: PerAppAudioProcessObserver {
    func currentProcesses() -> [AudioProcessInfo] {
      Self.snapshotProcesses()
    }

    func observe(_ onChange: @escaping @MainActor ([AudioProcessInfo]) -> Void)
      -> any PerAppAudioObservation
    {
      ProcessListObservation(onChange: onChange)
    }

    fileprivate static func processObjectIDs() -> [AudioObjectID] {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var size: UInt32 = 0
      guard
        AudioObjectGetPropertyDataSize(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
        size > 0
      else { return [] }
      let count = Int(size) / MemoryLayout<AudioObjectID>.size
      var list = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
      let status = list.withUnsafeMutableBytes { buffer in
        AudioObjectGetPropertyData(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, buffer.baseAddress!)
      }
      guard status == noErr else { return [] }
      return list.filter { $0 != kAudioObjectUnknown }
    }

    fileprivate static func snapshotProcesses() -> [AudioProcessInfo] {
      let selfPID = ProcessInfo.processInfo.processIdentifier
      var grouped: [String: (displayName: String, objectIDs: [UInt32], isRunningOutput: Bool)] =
        [:]

      for objectID in processObjectIDs() {
        guard let pid = readPID(objectID), pid != selfPID else { continue }
        guard let bundleID = readBundleID(objectID), !bundleID.isEmpty else { continue }
        let isRunning = readIsRunningOutput(objectID)
        let displayName =
          NSRunningApplication(processIdentifier: pid)?.localizedName
          ?? bundleID.split(separator: ".").last.map(String.init)
          ?? bundleID

        if var existing = grouped[bundleID] {
          existing.objectIDs.append(objectID)
          existing.isRunningOutput = existing.isRunningOutput || isRunning
          grouped[bundleID] = existing
        } else {
          grouped[bundleID] = (displayName, [objectID], isRunning)
        }
      }

      return grouped.map { bundleID, entry in
        AudioProcessInfo(
          bundleID: bundleID,
          displayName: entry.displayName,
          objectIDs: entry.objectIDs.sorted(),
          isRunningOutput: entry.isRunningOutput
        )
      }
    }

    private static func readPID(_ objectID: AudioObjectID) -> pid_t? {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyPID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var pid: pid_t = 0
      var size = UInt32(MemoryLayout<pid_t>.size)
      guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &pid) == noErr, pid > 0
      else { return nil }
      return pid
    }

    private static func readBundleID(_ objectID: AudioObjectID) -> String? {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyBundleID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var cfString: Unmanaged<CFString>?
      var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
      guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfString) == noErr,
        let cfString
      else { return nil }
      return cfString.takeRetainedValue() as String
    }

    private static func readIsRunningOutput(_ objectID: AudioObjectID) -> Bool {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyIsRunningOutput,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var running: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &running) == noErr else {
        return false
      }
      return running != 0
    }
  }

  /// Event-driven observer of `kAudioHardwarePropertyProcessObjectList` and per-process
  /// `kAudioProcessPropertyIsRunningOutput`. Removes dead per-process listeners immediately when
  /// processes disappear and removes every listener synchronously in `cancel()` / `isolated deinit`.
  @MainActor
  private final class ProcessListObservation: PerAppAudioObservation {
    private var onChange: (@MainActor ([AudioProcessInfo]) -> Void)?
    private var listAddress = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    private var listBlock: AudioObjectPropertyListenerBlock?
    private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var isCancelled = false

    init(onChange: @escaping @MainActor ([AudioProcessInfo]) -> Void) {
      self.onChange = onChange
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.handleChange(refreshProcessListeners: true)
        }
      }
      if AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &listAddress, DispatchQueue.main, block) == noErr
      {
        listBlock = block
      }
      syncProcessListeners(CoreAudioProcessObserver.processObjectIDs())
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      if let listBlock {
        _ = AudioObjectRemovePropertyListenerBlock(
          AudioObjectID(kAudioObjectSystemObject), &listAddress, DispatchQueue.main, listBlock)
      }
      listBlock = nil
      var runningAddress = Self.runningOutputAddress
      for (objectID, block) in processListeners {
        _ = AudioObjectRemovePropertyListenerBlock(
          objectID, &runningAddress, DispatchQueue.main, block)
      }
      processListeners.removeAll()
      onChange = nil
    }

    private func handleChange(refreshProcessListeners: Bool) {
      guard !isCancelled else { return }
      if refreshProcessListeners {
        syncProcessListeners(CoreAudioProcessObserver.processObjectIDs())
      }
      onChange?(CoreAudioProcessObserver.snapshotProcesses())
    }

    private func syncProcessListeners(_ currentIDs: [AudioObjectID]) {
      let currentSet = Set(currentIDs)
      var runningAddress = Self.runningOutputAddress

      // Immediately detach listeners for processes that exited.
      for (objectID, block) in Array(processListeners) where !currentSet.contains(objectID) {
        _ = AudioObjectRemovePropertyListenerBlock(
          objectID, &runningAddress, DispatchQueue.main, block)
        processListeners.removeValue(forKey: objectID)
      }

      // Attach listeners for newly seen processes.
      for objectID in currentIDs where processListeners[objectID] == nil {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
          MainActor.assumeIsolated {
            self?.handleChange(refreshProcessListeners: false)
          }
        }
        let status = AudioObjectAddPropertyListenerBlock(
          objectID, &runningAddress, DispatchQueue.main, block)
        if status == noErr {
          processListeners[objectID] = block
        }
      }
    }

    private static var runningOutputAddress: AudioObjectPropertyAddress {
      AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyIsRunningOutput,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    }
  }

  // MARK: Route Observer

  @MainActor
  final class CoreAudioPerAppRouteObserver: PerAppAudioRouteObserver {
    func observe(_ onChange: @escaping @MainActor () -> Void) -> any PerAppAudioObservation {
      PerAppDefaultOutputObservation(onChange: onChange)
    }
  }

  @MainActor
  private final class PerAppDefaultOutputObservation: PerAppAudioObservation {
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

  // MARK: Equalizer Coexistence

  /// Broadcasts actively tapped process object IDs via `NotificationCenter` so `PluginEqualizer`
  /// in the same app process excludes them from its global tap (plugins cannot import each other).
  @MainActor
  final class NotificationPerAppAudioExclusionPublisher: PerAppAudioTapExclusionPublisher {
    static let excludedChangedNotification = Notification.Name(
      "dev.notchhub.audio.perAppTappedProcesses")
    static let requestExcludedNotification = Notification.Name(
      "dev.notchhub.audio.requestPerAppTappedProcesses")

    private var lastPublished: Set<UInt32> = []
    private var requestToken: (any NSObjectProtocol)?
    private var isStopped = false

    init() {
      requestToken = NotificationCenter.default.addObserver(
        forName: Self.requestExcludedNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.repostCurrent()
        }
      }
    }

    isolated deinit {
      stop()
    }

    func publish(excludedProcessObjectIDs: Set<UInt32>) {
      lastPublished = excludedProcessObjectIDs
      guard !isStopped else { return }
      post(excludedProcessObjectIDs)
    }

    func stop() {
      guard !isStopped else { return }
      isStopped = true
      if let requestToken {
        NotificationCenter.default.removeObserver(requestToken)
      }
      requestToken = nil
      if !lastPublished.isEmpty {
        lastPublished.removeAll()
        post([])
      }
    }

    private func repostCurrent() {
      guard !isStopped else { return }
      post(lastPublished)
    }

    private func post(_ ids: Set<UInt32>) {
      NotificationCenter.default.post(
        name: Self.excludedChangedNotification,
        object: nil,
        userInfo: ["objectIDs": ids.sorted()]
      )
    }
  }
#endif
