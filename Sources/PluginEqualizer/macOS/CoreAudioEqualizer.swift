#if canImport(CoreAudio)
  import AppKit
  import CallActivityCore
  import CoreAudio
  import CoreAudioTapCore
  import Foundation
  import NotchPluginSDK
  import PluginMediaCore

  extension EqualizerPlugin {
    public convenience init(media: MediaCoordinator) {
      self.init(media: media, services: .live, clock: .system)
    }
  }

  extension EqualizerServices {
    @MainActor static var live: EqualizerServices {
      EqualizerServices(
        makeBackend: { CoreAudioEqualizerTap() },
        access: CoreAudioEqualizerCaptureAccess(),
        calls: CoreAudioCallActivityDetector(),
        routes: CoreAudioEqualizerRouteObserver(),
        excludedProcesses: NotificationExcludedProcessObserver(),
        outputActivity: CoreAudioEqualizerOutputActivityObserver(),
        open: { NSWorkspace.shared.open($0) },
        buildIdentity: CoreAudioBuildIdentity.live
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
      guard let selfObjectID = CoreAudioTapUtilities.currentProcessObjectID() else {
        throw .selfProcessUnavailable
      }
      // Exclude any process currently re-routed by `PluginPerAppAudio` so those apps are not
      // emitted twice (once EQ'd at full level, once attenuated/muted by Per-App Audio).
      let excluded = Array(
        Set([selfObjectID] + additionalExcludedProcessObjectIDs.map { AudioObjectID($0) })
      ).sorted()
      let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
      description.name = "Notch Hub Equalizer"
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

    func readFormat() throws(EqualizerError) -> EqualizerTapFormat {
      do {
        let format = try CoreAudioTapUtilities.readTapFormat(tapID: tapID)
        tapBufferCount = format.bufferCount
        return EqualizerTapFormat(
          sampleRate: format.sampleRate, channelCount: format.channelCount)
      } catch {
        throw Self.mapError(error)
      }
    }

    func createAggregateDevice() throws(EqualizerError) {
      guard let output = CoreAudioTapUtilities.defaultOutputDevice(), let tapUUID else {
        throw .noOutputDevice
      }
      do {
        // Because `.mutedWhenTapped` requires a safe output sub-device, refuse duplex/composite outputs.
        aggregateID = try CoreAudioTapUtilities.createPrivateAggregateDevice(
          name: "Notch Hub Equalizer",
          uidPrefix: EqualizerNaming.aggregateUIDPrefix,
          tapUUID: tapUUID,
          output: output,
          requireNonDuplex: true
        )
      } catch {
        throw Self.mapError(error)
      }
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
      CoreAudioTapUtilities.stopAndDestroyIOProc(aggregateID: aggregateID, ioProcID: &ioProcID)
    }

    func destroyAggregateDevice() {
      CoreAudioTapUtilities.destroyAggregateDevice(&aggregateID)
    }

    func destroyTap() {
      CoreAudioTapUtilities.destroyTap(&tapID)
    }

    private static func mapError(_ error: CoreAudioTapError) -> EqualizerError {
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
  }

  // MARK: Permission Probe

  /// Runs a short-lived `.unmuted` global tap probe on a dedicated serial queue to trigger the
  /// macOS System Audio Recording prompt without briefly muting system audio.
  struct CoreAudioEqualizerCaptureAccess: EqualizerCaptureAccess {
    private let probe = CoreAudioCaptureAccessProbe(
      label: "dev.notchhub.equalizer.probe",
      name: "Notch Hub Equalizer Probe"
    )

    func promptForAccess() async -> Bool {
      await probe.promptForAccess()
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

  extension CoreAudioDefaultOutputRouteObserver: EqualizerObservation {}

  @MainActor
  final class CoreAudioEqualizerRouteObserver: EqualizerRouteObserver {
    func observe(_ onChange: @escaping @MainActor () -> Void) -> any EqualizerObservation {
      CoreAudioDefaultOutputRouteObserver(onChange: onChange)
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
    private var defaultObserver: CoreAudioDefaultOutputRouteObserver?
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
      defaultObserver = CoreAudioDefaultOutputRouteObserver { [weak self] in
        self?.defaultDeviceChanged()
      }
      attach(CoreAudioTapUtilities.defaultOutputDeviceID())
      report()
    }

    isolated deinit {
      cancel()
    }

    func cancel() {
      guard !isCancelled else { return }
      isCancelled = true
      defaultObserver?.cancel()
      defaultObserver = nil
      detachDevice()
      onChange = nil
    }

    private func defaultDeviceChanged() {
      guard !isCancelled else { return }
      let next = CoreAudioTapUtilities.defaultOutputDeviceID()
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
      let isRunning = CoreAudioTapUtilities.isDeviceRunningSomewhere(device)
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
