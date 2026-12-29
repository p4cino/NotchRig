#if canImport(CoreAudio)
  import AppKit
  import CoreAudio
  import CoreAudioTapCore
  import Foundation
  import NotchPluginSDK
  import PluginMediaCore

  extension PerAppAudioPlugin {
    public convenience init() {
      self.init(services: .live, clock: .system)
    }
  }

  extension PerAppAudioServices {
    @MainActor static var live: PerAppAudioServices {
      PerAppAudioServices(
        makeBackend: { CoreAudioPerAppAudioTap() },
        access: CoreAudioPerAppCaptureAccess(),
        processes: CoreAudioProcessObserver(),
        routes: CoreAudioPerAppRouteObserver(),
        exclusions: NotificationPerAppAudioExclusionPublisher(),
        open: { NSWorkspace.shared.open($0) },
        buildIdentity: CoreAudioBuildIdentity.live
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
      description.name = "Notch Hub Per-App Audio"
      description.muteBehavior = .mutedWhenTapped
      description.isPrivate = true
      do {
        let created = try CoreAudioTapUtilities.createProcessTap(description: description)
        tapID = created.tapID
        tapUUID = created.uuid
      } catch {
        throw Self.mapError(error)
      }
    }

    func readFormat() throws(PerAppAudioError) -> PerAppAudioTapFormat {
      do {
        let format = try CoreAudioTapUtilities.readTapFormat(tapID: tapID)
        tapBufferCount = format.bufferCount
        return PerAppAudioTapFormat(
          sampleRate: format.sampleRate, channelCount: format.channelCount)
      } catch {
        throw Self.mapError(error)
      }
    }

    func createAggregateDevice() throws(PerAppAudioError) {
      guard let output = CoreAudioTapUtilities.defaultOutputDevice(), let tapUUID else {
        throw .noOutputDevice
      }
      do {
        // Because `.mutedWhenTapped` needs a safe output sub-device, refuse duplex/composite outputs.
        aggregateID = try CoreAudioTapUtilities.createPrivateAggregateDevice(
          name: "Notch Hub Per-App Audio",
          uidPrefix: PerAppAudioNaming.aggregateUIDPrefix,
          tapUUID: tapUUID,
          output: output,
          requireNonDuplex: true
        )
      } catch {
        throw Self.mapError(error)
      }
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
      CoreAudioTapUtilities.stopAndDestroyIOProc(aggregateID: aggregateID, ioProcID: &ioProcID)
    }

    func destroyAggregateDevice() {
      CoreAudioTapUtilities.destroyAggregateDevice(&aggregateID)
    }

    func destroyTap() {
      CoreAudioTapUtilities.destroyTap(&tapID)
    }

    private static func mapError(_ error: CoreAudioTapError) -> PerAppAudioError {
      switch error {
      case .unsupportedOutputDevice:
        .unsupportedOutputDevice
      case .createTapFailed(let status):
        .createTapFailed(status)
      case .formatUnavailable(let status):
        .formatUnavailable(status)
      case .unsupportedFormat:
        .unsupportedFormat
      case .createAggregateFailed(let status):
        .createAggregateFailed(status)
      }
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
  }

  // MARK: Permission Probe

  /// Runs a short-lived `.unmuted` global tap probe on a dedicated serial queue to trigger the
  /// macOS System Audio Recording prompt without briefly muting any app.
  struct CoreAudioPerAppCaptureAccess: PerAppAudioCaptureAccess {
    private let probe = CoreAudioCaptureAccessProbe(
      label: "dev.notchhub.per-app-audio.probe",
      name: "Notch Hub Per-App Audio Probe"
    )

    func promptForAccess() async -> Bool {
      await probe.promptForAccess()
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

  extension CoreAudioDefaultOutputRouteObserver: PerAppAudioObservation {}

  @MainActor
  final class CoreAudioPerAppRouteObserver: PerAppAudioRouteObserver {
    func observe(_ onChange: @escaping @MainActor () -> Void) -> any PerAppAudioObservation {
      CoreAudioDefaultOutputRouteObserver(onChange: onChange)
    }
  }

  // MARK: Equalizer Coexistence

  /// Broadcasts actively tapped process object IDs via `NotificationCenter` so `PluginEqualizer`
  /// in the same app process excludes them from its global tap (plugins cannot import each other).
  @MainActor
  final class NotificationPerAppAudioExclusionPublisher: PerAppAudioTapExclusionPublisher {
    private var lastPublished: Set<UInt32> = []
    private var requestToken: (any NSObjectProtocol)?
    private var isStopped = false

    init() {
      requestToken = NotificationCenter.default.addObserver(
        forName: AudioTapExclusionChannel.requestNotification,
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
        name: AudioTapExclusionChannel.changedNotification,
        object: nil,
        userInfo: AudioTapExclusionChannel.userInfo(for: ids)
      )
    }
  }
#endif
