#if canImport(CoreAudio)
  import AppKit
  import CoreAudio
  import CoreAudioTapCore
  import Foundation
  import NotchPluginSDK
  import PluginMediaCore

  extension AudioWaveformPlugin {
    public convenience init(media: MediaCoordinator) {
      self.init(media: media, services: .live, clock: .system)
    }
  }

  extension WaveformServices {
    @MainActor static var live: WaveformServices {
      WaveformServices(
        makeBackend: { CoreAudioProcessTap() },
        access: CoreAudioCaptureAccess(),
        routes: CoreAudioOutputRouteObserver(),
        open: { NSWorkspace.shared.open($0) },
        buildIdentity: CoreAudioBuildIdentity.live
      )
    }
  }

  // MARK: Backend

  /// One system-wide tap on a private aggregate device, following Apple's "Capturing system audio
  /// with Core Audio taps" sample.
  ///
  /// The tap is private, so other processes cannot see it, and `.unmuted`, so it only listens. The
  /// aggregate device uses the default output device as its main sub-device when it has no input
  /// streams and carries the tap with drift compensation. Not `Sendable`: it belongs to the session
  /// that owns it.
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
      description.name = "Notch Hub Waveform"
      description.muteBehavior = .unmuted
      description.isPrivate = true
      do {
        let created = try CoreAudioTapUtilities.createProcessTap(description: description)
        tapID = created.tapID
        tapUUID = created.uuid
      } catch {
        throw Self.mapError(error)
      }
    }

    func readFormat() throws(ProcessTapError) -> TapFormat {
      do {
        let format = try CoreAudioTapUtilities.readTapFormat(tapID: tapID)
        tapBufferCount = format.bufferCount
        return TapFormat(sampleRate: format.sampleRate, channelCount: format.channelCount)
      } catch {
        throw Self.mapError(error)
      }
    }

    func createAggregateDevice() throws(ProcessTapError) {
      guard let output = CoreAudioTapUtilities.defaultOutputDevice(), let tapUUID else {
        throw .noOutputDevice
      }
      do {
        // Leave duplex/composite outputs out of the aggregate so the microphone never activates.
        aggregateID = try CoreAudioTapUtilities.createPrivateAggregateDevice(
          name: "Notch Hub Waveform",
          uidPrefix: ProcessTapNaming.aggregateUIDPrefix,
          tapUUID: tapUUID,
          output: output,
          requireNonDuplex: false
        )
      } catch {
        throw Self.mapError(error)
      }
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
      CoreAudioTapUtilities.stopAndDestroyIOProc(aggregateID: aggregateID, ioProcID: &ioProcID)
    }

    func destroyAggregateDevice() {
      CoreAudioTapUtilities.destroyAggregateDevice(&aggregateID)
    }

    func destroyTap() {
      CoreAudioTapUtilities.destroyTap(&tapID)
    }

    private static func mapError(_ error: CoreAudioTapError) -> ProcessTapError {
      switch error {
      case .unsupportedOutputDevice:
        .createAggregateFailed(kAudioHardwareUnspecifiedError)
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
  }

  // MARK: Connect

  /// Makes macOS show the System Audio Recording prompt by creating an `.unmuted` global tap once
  /// on a dedicated serial queue and discarding it.
  struct CoreAudioCaptureAccess: AudioCaptureAccess {
    private let probe = CoreAudioCaptureAccessProbe(
      label: "dev.notchhub.audio-waveform.probe",
      name: "Notch Hub Waveform Probe"
    )

    func promptForAccess() async -> Bool {
      await probe.promptForAccess()
    }
  }

  // MARK: Output route

  extension CoreAudioDefaultOutputRouteObserver: CaptureObservation {}

  @MainActor
  final class CoreAudioOutputRouteObserver: OutputRouteObserver {
    func observe(_ onChange: @escaping @MainActor () -> Void) -> any CaptureObservation {
      CoreAudioDefaultOutputRouteObserver(onChange: onChange)
    }
  }
#endif
