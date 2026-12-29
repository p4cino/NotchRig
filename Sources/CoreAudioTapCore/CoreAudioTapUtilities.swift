#if canImport(CoreAudio)
  import CoreAudio
  import Foundation

  /// Bundle version plus executable size and modification timestamp. It changes on every build or
  /// update, which is when macOS may drop a System Audio Recording grant.
  public enum CoreAudioBuildIdentity {
    public static var live: String {
      let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
      let attributes = Bundle.main.executableURL.flatMap {
        try? FileManager.default.attributesOfItem(atPath: $0.path)
      }
      let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
      return "\(version)/\(size)/\(Int(modified))"
    }
  }

  /// Snapshot of the default output device relevant to aggregate-device clock and privacy rules.
  public struct CoreAudioOutputDevice: Hashable, Sendable {
    public let uid: String
    /// True when the device has input streams, is composite (aggregate/virtual), or cannot be read.
    public let hasInputStreams: Bool

    public init(uid: String, hasInputStreams: Bool) {
      self.uid = uid
      self.hasInputStreams = hasInputStreams
    }
  }

  /// Validated 32-bit float linear PCM tap format.
  public struct CoreAudioTapFormat: Hashable, Sendable {
    public let sampleRate: Double
    public let channelCount: Int
    /// Trailing buffer count belonging to the tap: `1` when interleaved, `channelCount` otherwise.
    public let bufferCount: Int

    public init(sampleRate: Double, channelCount: Int, bufferCount: Int) {
      self.sampleRate = sampleRate
      self.channelCount = channelCount
      self.bufferCount = bufferCount
    }
  }

  /// Shared errors raised while creating or inspecting Core Audio process taps and aggregates.
  public enum CoreAudioTapError: Error, Hashable, Sendable {
    case unsupportedOutputDevice
    case createTapFailed(Int32)
    case formatUnavailable(Int32)
    case unsupportedFormat
    case createAggregateFailed(Int32)
  }

  /// Shared Core Audio process tap, aggregate device, and system-object query utilities.
  public enum CoreAudioTapUtilities {
    public static func defaultOutputDeviceID() -> AudioObjectID? {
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

    public static func defaultOutputDevice() -> CoreAudioOutputDevice? {
      guard let device = defaultOutputDeviceID() else { return nil }

      var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceUID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var uid: Unmanaged<CFString>?
      var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
      guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid
      else { return nil }

      address.mSelector = kAudioDevicePropertyStreams
      address.mScope = kAudioObjectPropertyScopeInput
      var streamsSize: UInt32 = 0
      // An unreadable stream list counts as "has inputs": leaving the device out is the safe side.
      let hasInputs =
        AudioObjectGetPropertyDataSize(device, &address, 0, nil, &streamsSize) != noErr
        || streamsSize > 0

      // A Multi-Output or other aggregate/virtual device can hide a duplex device behind
      // output-only streams, so it counts as having input streams as well.
      address.mSelector = kAudioDevicePropertyTransportType
      address.mScope = kAudioObjectPropertyScopeGlobal
      var transport: UInt32 = 0
      var transportSize = UInt32(MemoryLayout<UInt32>.size)
      let isComposite =
        AudioObjectGetPropertyData(device, &address, 0, nil, &transportSize, &transport) != noErr
        || transport == kAudioDeviceTransportTypeAggregate
        || transport == kAudioDeviceTransportTypeVirtual

      return CoreAudioOutputDevice(
        uid: uid.takeRetainedValue() as String,
        hasInputStreams: hasInputs || isComposite)
    }

    /// Whether `device` is currently running across any of its streams.
    public static func isDeviceRunningSomewhere(_ device: AudioObjectID) -> Bool {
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

    /// Translates the current process's PID to its Core Audio process object ID.
    public static func currentProcessObjectID() -> AudioObjectID? {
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

    /// Assigns a fresh UUID to `description` and creates a Core Audio process tap.
    public static func createProcessTap(
      description: CATapDescription
    ) throws(CoreAudioTapError) -> (tapID: AudioObjectID, uuid: UUID) {
      let uuid = UUID()
      description.uuid = uuid
      var id = AudioObjectID(kAudioObjectUnknown)
      let status = AudioHardwareCreateProcessTap(description, &id)
      guard status == noErr, id != kAudioObjectUnknown else {
        throw .createTapFailed(status)
      }
      return (id, uuid)
    }

    /// Reads and validates a tap's stream format as 32-bit float linear PCM.
    public static func readTapFormat(tapID: AudioObjectID) throws(CoreAudioTapError)
      -> CoreAudioTapFormat
    {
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
      return CoreAudioTapFormat(
        sampleRate: format.mSampleRate,
        channelCount: Int(format.mChannelsPerFrame),
        bufferCount: isInterleaved ? 1 : Int(format.mChannelsPerFrame))
    }

    /// Creates a private aggregate device carrying the tap with drift compensation.
    ///
    /// When `requireNonDuplex` is `true`, duplex or composite outputs throw
    /// `.unsupportedOutputDevice` (used by `.mutedWhenTapped` routing plugins that need a safe
    /// output sub-device). When `false`, duplex/composite outputs are omitted as sub-devices so the
    /// tap runs standalone without ever activating a microphone stream.
    public static func createPrivateAggregateDevice(
      name: String,
      uidPrefix: String,
      tapUUID: UUID,
      output: CoreAudioOutputDevice,
      requireNonDuplex: Bool
    ) throws(CoreAudioTapError) -> AudioObjectID {
      if requireNonDuplex && output.hasInputStreams {
        throw .unsupportedOutputDevice
      }
      var description: [String: Any] = [
        kAudioAggregateDeviceNameKey: name,
        kAudioAggregateDeviceUIDKey: uidPrefix + UUID().uuidString,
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
      // An aggregate starts every input stream of its sub-devices, so duplex or composite outputs
      // are never attached as sub-devices.
      if !output.hasInputStreams {
        description[kAudioAggregateDeviceMainSubDeviceKey] = output.uid
        description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output.uid]]
      }
      var id = AudioObjectID(kAudioObjectUnknown)
      let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
      guard status == noErr, id != kAudioObjectUnknown else {
        throw .createAggregateFailed(status)
      }
      return id
    }

    /// Stops and destroys `ioProcID` on `aggregateID`, clearing `ioProcID` first.
    public static func stopAndDestroyIOProc(
      aggregateID: AudioObjectID,
      ioProcID: inout AudioDeviceIOProcID?
    ) {
      guard let procID = ioProcID else { return }
      ioProcID = nil
      AudioDeviceStop(aggregateID, procID)
      AudioDeviceDestroyIOProcID(aggregateID, procID)
    }

    /// Destroys `aggregateID` if valid and resets it to `kAudioObjectUnknown`.
    public static func destroyAggregateDevice(_ aggregateID: inout AudioObjectID) {
      guard aggregateID != kAudioObjectUnknown else { return }
      AudioHardwareDestroyAggregateDevice(aggregateID)
      aggregateID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Destroys `tapID` if valid and resets it to `kAudioObjectUnknown`.
    public static func destroyTap(_ tapID: inout AudioObjectID) {
      guard tapID != kAudioObjectUnknown else { return }
      AudioHardwareDestroyProcessTap(tapID)
      tapID = AudioObjectID(kAudioObjectUnknown)
    }
  }

  /// Runs a short-lived `.unmuted` global tap probe on a dedicated serial queue to trigger the
  /// macOS System Audio Recording prompt without muting system audio or blocking callers.
  public struct CoreAudioCaptureAccessProbe: Sendable {
    private let queue: DispatchQueue
    private let name: String

    public init(label: String, name: String) {
      self.queue = DispatchQueue(label: label, qos: .userInitiated)
      self.name = name
    }

    public func promptForAccess() async -> Bool {
      let name = self.name
      return await withCheckedContinuation { continuation in
        queue.async {
          let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
          description.name = name
          description.muteBehavior = .unmuted
          description.isPrivate = true
          guard
            var (tapID, _) = try? CoreAudioTapUtilities.createProcessTap(description: description)
          else {
            continuation.resume(returning: false)
            return
          }
          CoreAudioTapUtilities.destroyTap(&tapID)
          continuation.resume(returning: true)
        }
      }
    }
  }

  /// Listens to the system object for changes of the default output device.
  ///
  /// Core Audio delivers on the main queue, where `cancel()` also runs, so the `isCancelled` check
  /// prevents a late callback from reaching the caller.
  @MainActor
  public final class CoreAudioDefaultOutputRouteObserver {
    private var onChange: (@MainActor () -> Void)?
    private var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    /// Kept because Core Audio removes a listener by the identity of its block.
    private var block: AudioObjectPropertyListenerBlock?
    private var isCancelled = false

    public init(onChange: @escaping @MainActor () -> Void) {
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

    /// Synchronously and idempotently detaches the listener.
    public func cancel() {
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
