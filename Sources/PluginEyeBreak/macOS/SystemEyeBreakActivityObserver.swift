#if os(macOS)
  import AppKit
  import CoreAudio
  import Foundation
  import Synchronization

  /// Observes screen lock/unlock, system sleep/wake, and default input device activity (as a
  /// zero-permission proxy for an active call). Zero polling, zero audio capture, zero prompts.
  @MainActor
  final class SystemEyeBreakActivityObserver: EyeBreakActivityObserver {
    private var distributedObservers: [any NSObjectProtocol] = []
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var clockObservers: [any NSObjectProtocol] = []
    private var onEvent: (@MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void)?

    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var deviceRunningListener: AudioObjectPropertyListenerBlock?
    private var watchedInputDevice: AudioDeviceID = kAudioObjectUnknown
    private var isDeviceRunning = false
    private let generation = Mutex<UInt64>(0)

    private static var defaultInputAddress: AudioObjectPropertyAddress {
      AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
    }

    private static var isRunningSomewhereAddress: AudioObjectPropertyAddress {
      AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
    }

    isolated deinit {
      detach()
    }

    func attach(onEvent: @escaping @MainActor @Sendable (EyeBreakEnvironmentEvent) -> Void) {
      detach()
      self.onEvent = onEvent
      let activeGeneration = generation.withLock { value -> UInt64 in
        value &+= 1
        return value
      }

      let distributedCenter = DistributedNotificationCenter.default()
      let lockObserver = distributedCenter.addObserver(
        forName: Notification.Name("com.apple.screenIsLocked"),
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
          self.onEvent?(.screenLocked)
        }
      }
      let unlockObserver = distributedCenter.addObserver(
        forName: Notification.Name("com.apple.screenIsUnlocked"),
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
          self.onEvent?(.screenUnlocked)
        }
      }
      distributedObservers = [lockObserver, unlockObserver]

      let workspaceCenter = NSWorkspace.shared.notificationCenter
      let sleepObserver = workspaceCenter.addObserver(
        forName: NSWorkspace.willSleepNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
          self.onEvent?(.systemWillSleep)
        }
      }
      let wakeObserver = workspaceCenter.addObserver(
        forName: NSWorkspace.didWakeNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
          self.onEvent?(.systemDidWake)
        }
      }
      workspaceObservers = [sleepObserver, wakeObserver]

      // The wall clock or the time zone changed (travel, DST handling, a manual change): the
      // reminders recompute their armed date. Event-driven, no polling.
      clockObservers = [
        Notification.Name.NSSystemClockDidChange, Notification.Name.NSSystemTimeZoneDidChange,
      ].map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in
          MainActor.assumeIsolated {
            guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
            self.onEvent?(.clockChanged)
          }
        }
      }

      installDefaultInputListener(generation: activeGeneration)
      refreshWatchedInputDevice(generation: activeGeneration)
    }

    func detach() {
      generation.withLock { $0 &+= 1 }
      onEvent = nil

      let distributedCenter = DistributedNotificationCenter.default()
      for observer in distributedObservers {
        distributedCenter.removeObserver(observer)
      }
      distributedObservers.removeAll()

      let workspaceCenter = NSWorkspace.shared.notificationCenter
      for observer in workspaceObservers {
        workspaceCenter.removeObserver(observer)
      }
      workspaceObservers.removeAll()

      for observer in clockObservers {
        NotificationCenter.default.removeObserver(observer)
      }
      clockObservers.removeAll()

      removeDeviceRunningListener()
      removeDefaultInputListener()
      isDeviceRunning = false
    }

    private func installDefaultInputListener(generation activeGeneration: UInt64) {
      var address = Self.defaultInputAddress
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
            self.refreshWatchedInputDevice(generation: activeGeneration)
          }
        }
      }
      let status = AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        DispatchQueue.main,
        block
      )
      if status == noErr {
        defaultInputListener = block
      }
    }

    private func removeDefaultInputListener() {
      guard let block = defaultInputListener else { return }
      var address = Self.defaultInputAddress
      AudioObjectRemovePropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        DispatchQueue.main,
        block
      )
      defaultInputListener = nil
    }

    private func refreshWatchedInputDevice(generation activeGeneration: UInt64) {
      let currentDevice = Self.readDefaultInputDevice()
      if currentDevice != watchedInputDevice {
        removeDeviceRunningListener()
        watchedInputDevice = currentDevice
        if currentDevice != kAudioObjectUnknown {
          installDeviceRunningListener(on: currentDevice, generation: activeGeneration)
        }
      }
      emitRunningStateIfChanged()
    }

    private func installDeviceRunningListener(
      on device: AudioDeviceID,
      generation activeGeneration: UInt64
    ) {
      var address = Self.isRunningSomewhereAddress
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            guard let self, self.generation.withLock({ $0 }) == activeGeneration else { return }
            self.emitRunningStateIfChanged()
          }
        }
      }
      let status = AudioObjectAddPropertyListenerBlock(
        device,
        &address,
        DispatchQueue.main,
        block
      )
      if status == noErr {
        deviceRunningListener = block
      }
    }

    private func removeDeviceRunningListener() {
      guard watchedInputDevice != kAudioObjectUnknown, let block = deviceRunningListener else {
        deviceRunningListener = nil
        watchedInputDevice = kAudioObjectUnknown
        return
      }
      var address = Self.isRunningSomewhereAddress
      AudioObjectRemovePropertyListenerBlock(
        watchedInputDevice,
        &address,
        DispatchQueue.main,
        block
      )
      deviceRunningListener = nil
      watchedInputDevice = kAudioObjectUnknown
    }

    private func emitRunningStateIfChanged() {
      let nowRunning =
        watchedInputDevice != kAudioObjectUnknown
        && Self.readIsRunningSomewhere(device: watchedInputDevice)
      guard nowRunning != isDeviceRunning else { return }
      isDeviceRunning = nowRunning
      onEvent?(nowRunning ? .callStarted : .callEnded)
    }

    private static func readDefaultInputDevice() -> AudioDeviceID {
      var address = defaultInputAddress
      var deviceID = AudioDeviceID(kAudioObjectUnknown)
      var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
      let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &dataSize,
        &deviceID
      )
      return status == noErr ? deviceID : kAudioObjectUnknown
    }

    private static func readIsRunningSomewhere(device: AudioDeviceID) -> Bool {
      var address = isRunningSomewhereAddress
      var isRunning: UInt32 = 0
      var dataSize = UInt32(MemoryLayout<UInt32>.size)
      let status = AudioObjectGetPropertyData(
        device,
        &address,
        0,
        nil,
        &dataSize,
        &isRunning
      )
      return status == noErr && isRunning != 0
    }
  }
#endif
