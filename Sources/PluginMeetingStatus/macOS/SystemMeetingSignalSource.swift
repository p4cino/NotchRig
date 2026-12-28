#if os(macOS)
  import AVFoundation
  import AppKit
  import CoreAudio
  import Foundation

  /// Reads the microphone and the camera through public properties that need no permission:
  ///
  /// - CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` on each input device, and
  ///   `kAudioProcessPropertyIsRunningInput` on each audio process. These are hardware state
  ///   flags; nothing opens a stream, so the Microphone prompt is never involved.
  /// - `AVCaptureDevice.isInUseByAnotherApplication`, which Apple documents as key-value
  ///   observable. It only asks whether another app uses the camera; no session or input is
  ///   created, so the Camera prompt is never involved either.
  @MainActor
  final class SystemMeetingSignalSource: MeetingSignalSource {
    var snapshot: MeetingSignalSnapshot {
      let devices = CoreAudioInputReader.inputDevices()
      let raw = MeetingRawSignals(
        inputDeviceRunning: devices.contains { CoreAudioInputReader.isInputRunning($0) },
        inputClients: CoreAudioInputReader.inputClients(),
        cameraInUse: CameraUsageReader.isAnyCameraInUse()
      )
      return .interpret(raw, ownProcessID: ProcessInfo.processInfo.processIdentifier)
    }

    func observe(_ onChange: @escaping @MainActor () -> Void) -> any MeetingSignalObservation {
      SystemMeetingObservation(onChange: onChange)
    }
  }

  // MARK: CoreAudio reads

  enum CoreAudioInputReader {
    static func address(
      _ selector: AudioObjectPropertySelector,
      scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
      AudioObjectPropertyAddress(
        mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func objectIDs(of object: AudioObjectID, selector: AudioObjectPropertySelector)
      -> [AudioObjectID]
    {
      var address = address(selector)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0
      else { return [] }
      var list = [AudioObjectID](
        repeating: AudioObjectID(kAudioObjectUnknown),
        count: Int(size) / MemoryLayout<AudioObjectID>.size)
      let status = list.withUnsafeMutableBytes {
        AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!)
      }
      return status == noErr ? list.filter { $0 != kAudioObjectUnknown } : []
    }

    static func uint32(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> UInt32? {
      var address = address
      var value: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else {
        return nil
      }
      return value
    }

    static func hasStreams(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
      var address = address(kAudioDevicePropertyStreams, scope: scope)
      var size: UInt32 = 0
      return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    /// Devices that can capture. Output-only devices cannot be a microphone.
    static func inputDevices() -> [AudioObjectID] {
      objectIDs(
        of: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDevices
      )
      .filter { hasStreams($0, scope: kAudioObjectPropertyScopeInput) }
    }

    /// Whether some process runs the input side of `device`. On a device that has output streams
    /// the global flag also turns on for playback, so it is not used there: those devices (AirPods,
    /// a USB headset) are covered by the per-process flag instead.
    static func isInputRunning(_ device: AudioObjectID) -> Bool {
      let input = address(
        kAudioDevicePropertyDeviceIsRunningSomewhere, scope: kAudioObjectPropertyScopeInput)
      var probe = input
      if AudioObjectHasProperty(device, &probe), let value = uint32(device, input) {
        return value != 0
      }
      guard !hasStreams(device, scope: kAudioObjectPropertyScopeOutput) else { return false }
      return uint32(device, address(kAudioDevicePropertyDeviceIsRunningSomewhere)).map { $0 != 0 }
        ?? false
    }

    static func processObjects() -> [AudioObjectID] {
      objectIDs(
        of: AudioObjectID(kAudioObjectSystemObject),
        selector: kAudioHardwarePropertyProcessObjectList)
    }

    static func isProcessRunningInput(_ process: AudioObjectID) -> Bool {
      (uint32(process, address(kAudioProcessPropertyIsRunningInput)) ?? 0) != 0
    }

    /// The processes that run audio input, named by public API when possible.
    static func inputClients() -> [MeetingInputClient] {
      processObjects().compactMap { process in
        guard isProcessRunningInput(process), let pid = processID(process) else { return nil }
        let bundleID = bundleID(process)
        return MeetingInputClient(
          processID: pid, bundleID: bundleID, displayName: displayName(pid: pid, bundleID: bundleID)
        )
      }
    }

    private static func processID(_ process: AudioObjectID) -> Int32? {
      var address = address(kAudioProcessPropertyPID)
      var pid: pid_t = 0
      var size = UInt32(MemoryLayout<pid_t>.size)
      guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &pid) == noErr, pid > 0
      else { return nil }
      return pid
    }

    private static func bundleID(_ process: AudioObjectID) -> String? {
      var address = address(kAudioProcessPropertyBundleID)
      var string: Unmanaged<CFString>?
      var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
      guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &string) == noErr,
        let string
      else { return nil }
      let value = string.takeRetainedValue() as String
      return value.isEmpty ? nil : value
    }

    /// The app's name, from its process, or from the app that owns a helper's bundle id
    /// (`com.google.Chrome.helper` belongs to `com.google.Chrome`).
    private static func displayName(pid: Int32, bundleID: String?) -> String? {
      if let name = NSRunningApplication(processIdentifier: pid)?.localizedName, !name.isEmpty {
        return name
      }
      guard var parts = bundleID?.split(separator: ".").map(String.init) else { return nil }
      while parts.count > 2 {
        parts.removeLast()
        let candidate = parts.joined(separator: ".")
        if let name = NSRunningApplication.runningApplications(withBundleIdentifier: candidate)
          .first?.localizedName
        {
          return name
        }
      }
      return nil
    }
  }

  // MARK: Camera reads

  enum CameraUsageReader {
    /// Every camera the Mac can list. Listing needs no permission.
    static func cameras() -> [AVCaptureDevice] {
      AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
        mediaType: .video,
        position: .unspecified
      ).devices
    }

    static func isAnyCameraInUse() -> Bool {
      cameras().contains { $0.isInUseByAnotherApplication }
    }
  }

  // MARK: Observation

  /// Event-driven: one listener on the device list, one on the process list, one flag listener per
  /// input device and per audio process, and one KVO observer per camera. Every listener goes in
  /// `cancel()` (or `deinit`), and a late callback after it does nothing.
  @MainActor
  private final class SystemMeetingObservation: MeetingSignalObservation {
    private var onChange: (@MainActor () -> Void)?
    private var isCancelled = false

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var devicesAddress = CoreAudioInputReader.address(kAudioHardwarePropertyDevices)
    private var processesAddress = CoreAudioInputReader.address(
      kAudioHardwarePropertyProcessObjectList)
    private var devicesBlock: AudioObjectPropertyListenerBlock?
    private var processesBlock: AudioObjectPropertyListenerBlock?
    private var deviceListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]

    private var cameraObservers: [NSKeyValueObservation] = []
    private var cameraNotificationTokens: [any NSObjectProtocol] = []

    init(onChange: @escaping @MainActor () -> Void) {
      self.onChange = onChange

      let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.devicesChanged() }
      }
      if AudioObjectAddPropertyListenerBlock(
        system, &devicesAddress, DispatchQueue.main, devicesBlock)
        == noErr
      {
        self.devicesBlock = devicesBlock
      }
      let processesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.processesChanged() }
      }
      if AudioObjectAddPropertyListenerBlock(
        system, &processesAddress, DispatchQueue.main, processesBlock) == noErr
      {
        self.processesBlock = processesBlock
      }
      syncDeviceListeners()
      syncProcessListeners()

      let center = NotificationCenter.default
      for name in [
        AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification,
      ] {
        cameraNotificationTokens.append(
          center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.camerasChanged() }
          })
      }
      syncCameraObservers()
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      onChange = nil
      if let devicesBlock {
        _ = AudioObjectRemovePropertyListenerBlock(
          system, &devicesAddress, DispatchQueue.main, devicesBlock)
      }
      if let processesBlock {
        _ = AudioObjectRemovePropertyListenerBlock(
          system, &processesAddress, DispatchQueue.main, processesBlock)
      }
      devicesBlock = nil
      processesBlock = nil
      var deviceAddress = Self.deviceRunningAddress
      for (device, block) in deviceListeners {
        _ = AudioObjectRemovePropertyListenerBlock(
          device, &deviceAddress, DispatchQueue.main, block)
      }
      deviceListeners.removeAll()
      var processAddress = Self.processRunningAddress
      for (process, block) in processListeners {
        _ = AudioObjectRemovePropertyListenerBlock(
          process, &processAddress, DispatchQueue.main, block)
      }
      processListeners.removeAll()
      cameraObservers.removeAll()  // Invalidates each observation.
      for token in cameraNotificationTokens {
        NotificationCenter.default.removeObserver(token)
      }
      cameraNotificationTokens.removeAll()
    }

    // MARK: Events

    private func notify() {
      guard !isCancelled else { return }
      onChange?()
    }

    private func devicesChanged() {
      guard !isCancelled else { return }
      syncDeviceListeners()
      notify()
    }

    private func processesChanged() {
      guard !isCancelled else { return }
      syncProcessListeners()
      notify()
    }

    private func camerasChanged() {
      guard !isCancelled else { return }
      syncCameraObservers()
      notify()
    }

    // MARK: Listener bookkeeping

    private static var deviceRunningAddress: AudioObjectPropertyAddress {
      CoreAudioInputReader.address(
        kAudioDevicePropertyDeviceIsRunningSomewhere, scope: kAudioObjectPropertyScopeInput)
    }

    private static var processRunningAddress: AudioObjectPropertyAddress {
      CoreAudioInputReader.address(kAudioProcessPropertyIsRunningInput)
    }

    private func syncDeviceListeners() {
      let current = Set(CoreAudioInputReader.inputDevices())
      var address = Self.deviceRunningAddress
      for (device, block) in deviceListeners where !current.contains(device) {
        _ = AudioObjectRemovePropertyListenerBlock(device, &address, DispatchQueue.main, block)
        deviceListeners[device] = nil
      }
      for device in current where deviceListeners[device] == nil {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
          MainActor.assumeIsolated { self?.notify() }
        }
        if AudioObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main, block)
          == noErr
        {
          deviceListeners[device] = block
        }
      }
    }

    private func syncProcessListeners() {
      let current = Set(CoreAudioInputReader.processObjects())
      var address = Self.processRunningAddress
      for (process, block) in processListeners where !current.contains(process) {
        _ = AudioObjectRemovePropertyListenerBlock(process, &address, DispatchQueue.main, block)
        processListeners[process] = nil
      }
      for process in current where processListeners[process] == nil {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
          MainActor.assumeIsolated { self?.notify() }
        }
        if AudioObjectAddPropertyListenerBlock(process, &address, DispatchQueue.main, block)
          == noErr
        {
          processListeners[process] = block
        }
      }
    }

    private func syncCameraObservers() {
      cameraObservers.removeAll()
      for camera in CameraUsageReader.cameras() {
        cameraObservers.append(
          camera.observe(\.isInUseByAnotherApplication, options: []) { [weak self] _, _ in
            DispatchQueue.main.async {
              MainActor.assumeIsolated { self?.notify() }
            }
          })
      }
    }
  }
#endif
