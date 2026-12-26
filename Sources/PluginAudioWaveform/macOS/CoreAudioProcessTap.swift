#if canImport(CoreAudio)
  import AppKit
  import CoreAudio
  import Foundation
  import NotchPluginSDK
  import PluginMediaCore

  // The only file that touches Core Audio's process tap, aggregate device and IO proc. Issue #46
  // (per-app audio and equalizer) lifts it together with ProcessTap.swift and SampleRing.swift.

  extension AudioWaveformPlugin {
    public convenience init(media: MediaCoordinator) {
      self.init(media: media, services: .live, clock: .system)
    }
  }

  extension WaveformServices {
    /// The bundle version plus the executable's size and modification date: it changes with every
    /// build and update, which is when macOS may drop the System Audio Recording grant.
    static var liveBuildIdentity: String {
      let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
      let attributes = Bundle.main.executableURL.flatMap {
        try? FileManager.default.attributesOfItem(atPath: $0.path)
      }
      let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
      return "\(version)/\(size)/\(Int(modified))"
    }

    @MainActor static var live: WaveformServices {
      WaveformServices(
        makeBackend: { CoreAudioProcessTap() },
        access: CoreAudioCaptureAccess(),
        routes: CoreAudioOutputRouteObserver(),
        open: { NSWorkspace.shared.open($0) },
        buildIdentity: Self.liveBuildIdentity
      )
    }
  }

  // MARK: Backend

  /// One system-wide tap on a private aggregate device, following Apple's "Capturing system audio
  /// with Core Audio taps" sample.
  ///
  /// The tap is private, so other processes cannot see it, and `.unmuted`, so it only listens. The
  /// aggregate device uses the default output device as its main sub-device and carries the tap
  /// with drift compensation. Not `Sendable`: it belongs to the session that owns it.
  final class CoreAudioProcessTap: ProcessTapBackend {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapUUID: UUID?
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    /// How many of the buffers at the end of the IO proc's input list belong to the tap: one for an
    /// interleaved format, one per channel otherwise. Set by `readFormat()`.
    private var tapBufferCount = 1

    func createTap() throws(ProcessTapError) {
      let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
      let uuid = UUID()
      description.uuid = uuid
      description.name = "Notch Hub Waveform"
      description.muteBehavior = .unmuted
      description.isPrivate = true
      var id = AudioObjectID(kAudioObjectUnknown)
      let status = AudioHardwareCreateProcessTap(description, &id)
      guard status == noErr else { throw .createTapFailed(status) }
      tapID = id
      tapUUID = uuid
    }

    func readFormat() throws(ProcessTapError) -> TapFormat {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioTapPropertyFormat,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var format = AudioStreamBasicDescription()
      var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
      let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
      guard status == noErr else { throw .formatUnavailable(status) }
      // Only the sample type is checked here. The channel layout is read from every buffer the IO
      // proc receives.
      let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
      guard format.mFormatID == kAudioFormatLinearPCM, isFloat, format.mBitsPerChannel == 32,
        format.mChannelsPerFrame > 0
      else { throw .unsupportedFormat }
      let isInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
      tapBufferCount = isInterleaved ? 1 : Int(format.mChannelsPerFrame)
      return TapFormat(sampleRate: format.mSampleRate, channelCount: Int(format.mChannelsPerFrame))
    }

    func createAggregateDevice() throws(ProcessTapError) {
      guard let output = Self.defaultOutputDevice(), let tapUUID else {
        throw .noOutputDevice
      }
      var description: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Notch Hub Waveform",
        kAudioAggregateDeviceUIDKey: ProcessTapNaming.aggregateUIDPrefix + UUID().uuidString,
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceIsStackedKey: false,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceTapListKey: [
          [
            kAudioSubTapDriftCompensationKey: true,
            kAudioSubTapUIDKey: tapUUID.uuidString,
          ]
        ],
      ]
      // The output device is the aggregate's clock, as in Apple's sample, but only when it has no
      // input streams. An aggregate starts every input stream of its sub-devices, so a duplex
      // output (AirPods, a USB headset or interface) would switch its microphone on, which the user
      // never agreed to. Such a device is left out and the tap runs on its own.
      if !output.hasInputStreams {
        description[kAudioAggregateDeviceMainSubDeviceKey] = output.uid
        description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output.uid]]
      }
      var id = AudioObjectID(kAudioObjectUnknown)
      let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
      guard status == noErr else { throw .createAggregateFailed(status) }
      aggregateID = id
    }

    func startIO(into ring: SampleRing) throws(ProcessTapError) {
      var procID: AudioDeviceIOProcID?
      // A nil queue makes Core Audio call the block directly on its real-time IO thread
      // (AudioHardware.h, AudioDeviceCreateIOProcIDWithBlock).
      let created = AudioDeviceCreateIOProcIDWithBlock(
        &procID, aggregateID, nil, Self.makeIOBlock(ring: ring, tapBufferCount: tapBufferCount))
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

    /// Builds the IO block outside any actor. A closure formed in a main-actor context would carry
    /// an executor check that traps on the Core Audio thread.
    ///
    /// Real-time rules: the block captures only the ring, allocates nothing, takes no lock, sends no
    /// Objective-C message, logs nothing and never writes the output buffers. Whether the buffers
    /// are interleaved or one per channel is decided from each buffer on every call.
    private nonisolated static func makeIOBlock(
      ring: SampleRing, tapBufferCount: Int
    ) -> AudioDeviceIOBlock {
      { _, inputData, _, _, _ in
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        MonoMixdown.mix(into: ring, bufferCount: list.count, trailing: tapBufferCount) { index in
          let buffer = list[index]
          let channels = Int(buffer.mNumberChannels)
          guard let data = buffer.mData, channels > 0 else {
            return MixBuffer(samples: UnsafeBufferPointer(start: nil, count: 0), channels: 0)
          }
          let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
          return MixBuffer(
            samples: UnsafeBufferPointer(
              start: data.assumingMemoryBound(to: Float.self), count: count),
            channels: channels)
        }
      }
    }

    private struct OutputDevice {
      let uid: String
      /// True when the device may start an input stream, or its streams cannot be known.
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
      guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr,
        let uid
      else { return nil }

      address.mSelector = kAudioDevicePropertyStreams
      address.mScope = kAudioObjectPropertyScopeInput
      var streamsSize: UInt32 = 0
      // An unreadable stream list counts as "has inputs": leaving the device out is the safe side.
      let hasInputs =
        AudioObjectGetPropertyDataSize(device, &address, 0, nil, &streamsSize) != noErr
        || streamsSize > 0

      // A Multi-Output or other aggregate device can hide a duplex device behind output-only
      // streams, so it is left out as well.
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

  // MARK: Connect

  /// Makes macOS show the System Audio Recording prompt by creating a tap once and discarding it.
  ///
  /// The prompt can block the call that triggers it, so the probe runs on its own serial queue and
  /// the caller only awaits a continuation: neither the main actor nor the cooperative pool waits.
  struct CoreAudioCaptureAccess: AudioCaptureAccess {
    private static let queue = DispatchQueue(
      label: "dev.notchhub.audio-waveform.probe", qos: .userInitiated)

    func promptForAccess() async -> Bool {
      await withCheckedContinuation { continuation in
        Self.queue.async {
          continuation.resume(returning: ProcessTapProbe.run(backend: CoreAudioProcessTap()))
        }
      }
    }
  }

  // MARK: Output route

  @MainActor
  final class CoreAudioOutputRouteObserver: OutputRouteObserver {
    func observe(_ onChange: @escaping @MainActor () -> Void) -> any CaptureObservation {
      DefaultOutputObservation(onChange: onChange)
    }
  }

  /// Listens to the system object for changes of the default output device.
  ///
  /// Core Audio delivers on the main queue, where `cancel()` also runs, so the `isCancelled` check
  /// on arrival keeps a late callback from reaching the caller (same pattern as the microphone
  /// plugin).
  @MainActor
  private final class DefaultOutputObservation: CaptureObservation {
    private var onChange: (@MainActor () -> Void)?
    private var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    /// Kept because Core Audio removes a listener by the identity of its block.
    private var block: AudioObjectPropertyListenerBlock?
    private var isCancelled = false

    init(onChange: @escaping @MainActor () -> Void) {
      self.onChange = onChange
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        // The listener queue is the main queue, so the main actor is the current executor.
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

    /// Releasing the observation without cancelling it must not leave the listener behind.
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
#endif
