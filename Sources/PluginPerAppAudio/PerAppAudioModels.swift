import Foundation
import Synchronization

/// Shared naming contract with `PluginAudioOutput`.
///
/// `PluginAudioOutput` hides every device whose UID starts with `"dev.notchhub."`. Plugins cannot
/// import each other, so keep both constants in step.
enum PerAppAudioNaming {
  static let aggregateUIDPrefix = "dev.notchhub.per-app-audio."
}

enum PerAppAudioError: Error, Hashable, Sendable {
  case noOutputDevice
  /// The default output device has input streams (duplex) or is composite (aggregate/virtual).
  /// Routing `.mutedWhenTapped` audio through it would either activate its microphone without
  /// consent or leave the tap without a safe output stream.
  case unsupportedOutputDevice
  /// `AudioHardwareCreateProcessTap` failed; payload is its `OSStatus`.
  case createTapFailed(Int32)
  /// The tap delivers something other than 32-bit float linear PCM.
  case unsupportedFormat
  /// The tap's format could not be read; payload is its `OSStatus`.
  case formatUnavailable(Int32)
  case createAggregateFailed(Int32)
  case startFailed(Int32)

  var message: String {
    switch self {
    case .noOutputDevice:
      L10n.string("No default output device is available.")
    case .unsupportedOutputDevice:
      L10n.string(
        "Per-app routing is paused for duplex or virtual outputs to avoid activating your microphone."
      )
    case .createTapFailed(let status):
      L10n.format("Could not create process tap (%d).", status)
    case .unsupportedFormat:
      L10n.string("Unsupported audio format.")
    case .formatUnavailable(let status):
      L10n.format("Could not read tap audio format (%d).", status)
    case .createAggregateFailed(let status):
      L10n.format("Could not create private audio device (%d).", status)
    case .startFailed(let status):
      L10n.format("Could not start audio processing (%d).", status)
    }
  }
}

struct PerAppAudioTapFormat: Hashable, Sendable {
  var sampleRate: Double
  var channelCount: Int
}

/// One discovered application that participates in Core Audio, grouped by bundle identifier so
/// multi-process apps (browsers, Electron apps) are tapped together.
struct AudioProcessInfo: Identifiable, Hashable, Sendable {
  var id: String { bundleID }
  let bundleID: String
  let displayName: String
  /// All Core Audio process `AudioObjectID`s currently belonging to this bundle ID.
  var objectIDs: [UInt32]
  /// True when any process of this app is currently running an output stream.
  var isRunningOutput: Bool

  /// Stable ordering: running output first, then display name, then bundle ID.
  static func sorted(_ items: [AudioProcessInfo]) -> [AudioProcessInfo] {
    items.sorted { lhs, rhs in
      if lhs.isRunningOutput != rhs.isRunningOutput {
        return lhs.isRunningOutput && !rhs.isRunningOutput
      }
      let nameOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
      if nameOrder != .orderedSame {
        return nameOrder == .orderedAscending
      }
      return lhs.bundleID < rhs.bundleID
    }
  }
}

/// Persisted per-application volume and mute preference, keyed by bundle identifier.
struct AppVolumePreference: Codable, Equatable, Sendable {
  /// Clamped linear gain in `0.0...1.0`.
  var volume: Double
  var isMuted: Bool

  static let unity = AppVolumePreference(volume: 1.0, isMuted: false)

  init(volume: Double = 1.0, isMuted: Bool = false) {
    self.volume = Self.clamp(volume)
    self.isMuted = isMuted
  }

  /// Effective linear gain to apply to the tapped audio.
  var effectiveGain: Float {
    isMuted ? 0.0 : Float(Self.clamp(volume))
  }

  /// Only apps that are muted or attenuated below 100% need an active process tap.
  var needsTap: Bool {
    isMuted || Self.clamp(volume) < 0.9999
  }

  static func clamp(_ value: Double) -> Double {
    guard value.isFinite else { return 0.0 }
    return min(1.0, max(0.0, value))
  }
}

/// Persisted plugin preferences.
struct PerAppAudioPreferences: Codable, Equatable, Sendable {
  static let key = "preferences"

  /// Records that the user pressed Connect; macOS offers no public API to read the grant answer.
  var isConnected = false
  /// `PerAppAudioServices.buildIdentity` when the user pressed Connect.
  var connectedBuild: String?
  /// Per-bundle-ID volume and mute settings, preserved across disconnects and rebuilds.
  var appPreferences: [String: AppVolumePreference] = [:]

  func preference(for bundleID: String) -> AppVolumePreference {
    appPreferences[bundleID] ?? .unity
  }

  mutating func setPreference(_ pref: AppVolumePreference, for bundleID: String) {
    if pref.needsTap {
      appPreferences[bundleID] = AppVolumePreference(
        volume: AppVolumePreference.clamp(pref.volume),
        isMuted: pref.isMuted
      )
    } else {
      appPreferences.removeValue(forKey: bundleID)
    }
  }
}

/// Lock-free atomic gain and mute parameters shared between the main actor and the Core Audio IO
/// thread. Uses only `Synchronization.Atomic` properties so there is no `@unchecked Sendable`.
final class PerAppAudioGainState: Sendable {
  private let targetGainBits: Atomic<UInt32>
  private let mutedFlag: Atomic<UInt8>
  /// Real-time thread only: last smoothed linear gain applied on the previous frame.
  private let smoothedGainBits: Atomic<UInt32>

  init(volume: Double = 1.0, isMuted: Bool = false) {
    let clamped = Self.sanitize(Float(AppVolumePreference.clamp(volume)))
    let initial = isMuted ? Float(0.0) : clamped
    targetGainBits = Atomic(clamped.bitPattern)
    mutedFlag = Atomic(isMuted ? 1 : 0)
    smoothedGainBits = Atomic(initial.bitPattern)
  }

  var targetGain: Float {
    Float(bitPattern: targetGainBits.load(ordering: .acquiring))
  }

  var isMuted: Bool {
    mutedFlag.load(ordering: .acquiring) != 0
  }

  var smoothedGain: Float {
    Float(bitPattern: smoothedGainBits.load(ordering: .relaxed))
  }

  func update(volume: Double, isMuted: Bool) {
    let clamped = Self.sanitize(Float(AppVolumePreference.clamp(volume)))
    targetGainBits.store(clamped.bitPattern, ordering: .releasing)
    mutedFlag.store(isMuted ? 1 : 0, ordering: .releasing)
  }

  func effectiveTarget() -> Float {
    if mutedFlag.load(ordering: .acquiring) != 0 {
      return 0.0
    }
    return Self.sanitize(Float(bitPattern: targetGainBits.load(ordering: .acquiring)))
  }

  func loadSmoothed() -> Float {
    Self.sanitize(Float(bitPattern: smoothedGainBits.load(ordering: .relaxed)))
  }

  func storeSmoothed(_ value: Float) {
    smoothedGainBits.store(Self.sanitize(value).bitPattern, ordering: .relaxed)
  }

  private static func sanitize(_ value: Float) -> Float {
    guard value.isFinite else { return 0.0 }
    return min(1.0, max(0.0, value))
  }
}

/// One audio buffer descriptor passed into `PerAppAudioProcessor` without heap allocation.
struct PerAppAudioBufferView {
  let samples: UnsafeBufferPointer<Float>
  let channels: Int
}

/// Mutable output audio buffer descriptor passed into `PerAppAudioProcessor`.
struct PerAppAudioMutableBufferView {
  let samples: UnsafeMutableBufferPointer<Float>
  let channels: Int
}

/// Real-time safe gain/mute processor. Allocates nothing, takes no lock, and is pure Swift so it
/// is tested directly on Linux.
enum PerAppAudioProcessor {
  /// First-order smoothing factor per frame (~5 ms time constant at 48 kHz).
  static let defaultSmoothingCoeff: Float = 0.004

  /// Processes a single frame gain step toward `target`.
  static func nextGain(current: Float, target: Float, smoothing: Float = defaultSmoothingCoeff)
    -> Float
  {
    let safeCurrent = current.isFinite ? min(1.0, max(0.0, current)) : 0.0
    let safeTarget = target.isFinite ? min(1.0, max(0.0, target)) : 0.0
    let diff = safeTarget - safeCurrent
    if abs(diff) < 1e-5 {
      return safeTarget
    }
    return safeCurrent + diff * smoothing
  }

  /// Processes `trailingTapCount` input buffers from `input` into `output`, advancing the gain
  /// ramp exactly once per frame so non-interleaved stereo channels never receive different ramps.
  ///
  /// Any output frames or channels not covered by input are explicitly zeroed so stale audio never
  /// leaks to hardware.
  static func process(
    gainState: PerAppAudioGainState,
    inputBufferCount: Int,
    trailingTapCount: Int,
    inputAt: (Int) -> PerAppAudioBufferView,
    outputBufferCount: Int,
    outputAt: (Int) -> PerAppAudioMutableBufferView,
    smoothing: Float = defaultSmoothingCoeff
  ) {
    // Always clear all output buffers if tap input is absent or malformed.
    guard inputBufferCount > 0, trailingTapCount > 0, outputBufferCount > 0 else {
      zeroAll(outputBufferCount: outputBufferCount, outputAt: outputAt)
      return
    }

    let tapStart = max(0, inputBufferCount - trailingTapCount)
    let activeTapBuffers = inputBufferCount - tapStart
    guard activeTapBuffers > 0 else {
      zeroAll(outputBufferCount: outputBufferCount, outputAt: outputAt)
      return
    }

    let firstIn = inputAt(tapStart)
    let firstOut = outputAt(0)
    guard firstIn.channels > 0, firstOut.channels > 0 else {
      zeroAll(outputBufferCount: outputBufferCount, outputAt: outputAt)
      return
    }

    let inFrames = firstIn.samples.count / firstIn.channels
    let outFrames = firstOut.samples.count / firstOut.channels
    let frames = min(inFrames, outFrames)
    let target = gainState.effectiveTarget()
    var currentGain = gainState.loadSmoothed()

    // Determine total logical input channels available across the tap buffers.
    let isInputInterleaved = activeTapBuffers == 1 && firstIn.channels > 1
    let isOutputInterleaved = outputBufferCount == 1 && firstOut.channels > 1
    let inputChannelCount = isInputInterleaved ? firstIn.channels : activeTapBuffers
    let outputChannelCount = isOutputInterleaved ? firstOut.channels : outputBufferCount

    for frame in 0..<frames {
      currentGain = nextGain(current: currentGain, target: target, smoothing: smoothing)
      for channel in 0..<outputChannelCount {
        let sourceChannel: Int
        if channel < inputChannelCount {
          sourceChannel = channel
        } else if inputChannelCount == 1 {
          // Duplicate mono tap across stereo/multichannel output.
          sourceChannel = 0
        } else {
          // Zero extra channels beyond the tap.
          writeSample(
            0.0, frame: frame, channel: channel, isInterleaved: isOutputInterleaved,
            outputAt: outputAt)
          continue
        }

        let raw = readSample(
          frame: frame, channel: sourceChannel, tapStart: tapStart,
          isInterleaved: isInputInterleaved, inputAt: inputAt)
        let sample = raw.isFinite ? raw * currentGain : 0.0
        writeSample(
          sample, frame: frame, channel: channel, isInterleaved: isOutputInterleaved,
          outputAt: outputAt)
      }
    }

    // Zero any trailing output frames beyond `frames` and any extra channels inside multi-channel
    // non-interleaved output buffers so stale hardware buffer data never plays.
    for outIndex in 0..<outputBufferCount {
      let out = outputAt(outIndex)
      if !isOutputInterleaved && out.channels > 1 {
        for frame in 0..<frames {
          let base = frame * out.channels
          for ch in 1..<out.channels {
            let idx = base + ch
            if idx < out.samples.count {
              out.samples[idx] = 0.0
            }
          }
        }
      }
      let startSample = frames * out.channels
      if startSample < out.samples.count {
        for idx in startSample..<out.samples.count {
          out.samples[idx] = 0.0
        }
      }
    }

    gainState.storeSmoothed(currentGain)
  }

  private static func zeroAll(
    outputBufferCount: Int, outputAt: (Int) -> PerAppAudioMutableBufferView
  ) {
    for outIndex in 0..<outputBufferCount {
      let out = outputAt(outIndex)
      for idx in 0..<out.samples.count {
        out.samples[idx] = 0.0
      }
    }
  }

  private static func readSample(
    frame: Int,
    channel: Int,
    tapStart: Int,
    isInterleaved: Bool,
    inputAt: (Int) -> PerAppAudioBufferView
  ) -> Float {
    if isInterleaved {
      let buf = inputAt(tapStart)
      let index = frame * buf.channels + channel
      guard index >= 0, index < buf.samples.count else { return 0.0 }
      return buf.samples[index]
    } else {
      let buf = inputAt(tapStart + channel)
      let index = frame * buf.channels
      guard index >= 0, index < buf.samples.count else { return 0.0 }
      return buf.samples[index]
    }
  }

  private static func writeSample(
    _ value: Float,
    frame: Int,
    channel: Int,
    isInterleaved: Bool,
    outputAt: (Int) -> PerAppAudioMutableBufferView
  ) {
    if isInterleaved {
      let buf = outputAt(0)
      let index = frame * buf.channels + channel
      guard index >= 0, index < buf.samples.count else { return }
      buf.samples[index] = value
    } else {
      let buf = outputAt(channel)
      let index = frame * buf.channels
      guard index >= 0, index < buf.samples.count else { return }
      buf.samples[index] = value
    }
  }
}
