import Foundation

/// Shared naming contract with `PluginAudioOutput`.
///
/// `PluginAudioOutput` hides every device whose UID starts with `"dev.notchhub."`. Plugins cannot
/// import each other, so keep both constants in step.
enum EqualizerNaming {
  static let aggregateUIDPrefix = "dev.notchhub.equalizer."
}

enum EqualizerError: Error, Hashable, Sendable {
  case noOutputDevice
  /// The default output device has input streams (duplex) or is composite (aggregate/virtual).
  /// Routing `.mutedWhenTapped` audio through it would either activate its microphone without
  /// consent or leave the tap without a safe output stream.
  case unsupportedOutputDevice
  /// Could not translate our own PID to a Core Audio process object ID; failing closed prevents a
  /// global `.mutedWhenTapped` feedback loop.
  case selfProcessUnavailable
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
        "EQ routing is paused for duplex or virtual outputs to avoid activating your microphone.")
    case .selfProcessUnavailable:
      L10n.string("Could not register Notch Hub with Core Audio to prevent feedback.")
    case .createTapFailed(let status):
      L10n.format("Could not create audio tap (%d).", status)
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

struct EqualizerTapFormat: Hashable, Sendable {
  var sampleRate: Double
  var channelCount: Int
}

/// One of the 5 fixed graphic EQ bands.
struct EqualizerBand: Identifiable, Hashable, Sendable {
  static let minGainDB: Double = -12.0
  static let maxGainDB: Double = 12.0

  let index: Int
  let frequencyHz: Double
  let label: String

  var id: Int { index }

  static let all: [EqualizerBand] = [
    EqualizerBand(index: 0, frequencyHz: 60.0, label: "60 Hz"),
    EqualizerBand(index: 1, frequencyHz: 230.0, label: "230 Hz"),
    EqualizerBand(index: 2, frequencyHz: 910.0, label: "910 Hz"),
    EqualizerBand(index: 3, frequencyHz: 3_600.0, label: "3.6 kHz"),
    EqualizerBand(index: 4, frequencyHz: 14_000.0, label: "14 kHz"),
  ]

  static func clampGain(_ gainDB: Double) -> Double {
    guard gainDB.isFinite else { return 0.0 }
    return min(maxGainDB, max(minGainDB, gainDB))
  }

  static func sanitizeGains(_ gains: [Double]) -> [Double] {
    (0..<all.count).map { index in
      guard index < gains.count else { return 0.0 }
      return clampGain(gains[index])
    }
  }
}

/// Built-in equalizer presets plus user-edited `.custom`.
enum EqualizerPreset: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case flat
  case bassBoost
  case vocal
  case podcast
  case rock
  case electronic
  case custom

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .flat: L10n.string("Flat")
    case .bassBoost: L10n.string("Bass Boost")
    case .vocal: L10n.string("Vocal")
    case .podcast: L10n.string("Podcast")
    case .rock: L10n.string("Rock")
    case .electronic: L10n.string("Electronic")
    case .custom: L10n.string("Custom")
    }
  }

  /// Built-in presets in selector order (excluding `.custom`).
  static let builtIn: [EqualizerPreset] = [
    .flat, .bassBoost, .vocal, .podcast, .rock, .electronic,
  ]

  /// Fixed 5-band dB gains for built-in presets (returns zeros for `.custom`, whose gains live in
  /// `EqualizerPreferences.customGains`).
  var gains: [Double] {
    switch self {
    case .flat: [0.0, 0.0, 0.0, 0.0, 0.0]
    case .bassBoost: [6.0, 4.0, 0.0, 0.0, 1.0]
    case .vocal: [-2.0, 0.0, 4.0, 3.0, 1.0]
    case .podcast: [-3.0, 1.0, 5.0, 4.0, 0.0]
    case .rock: [5.0, 2.0, -1.0, 3.0, 5.0]
    case .electronic: [6.0, 3.0, -1.0, 2.0, 5.0]
    case .custom: [0.0, 0.0, 0.0, 0.0, 0.0]
    }
  }
}

/// Persisted equalizer preferences.
struct EqualizerPreferences: Codable, Equatable, Sendable {
  static let key = "preferences"

  /// Records that the user pressed Connect; macOS offers no public API to read the grant answer.
  var isConnected = false
  /// `EqualizerServices.buildIdentity` when the user pressed Connect.
  var connectedBuild: String?
  var isEnabled = true
  /// Fallback preset applied when no player-specific binding matches the active source.
  var defaultPreset = EqualizerPreset.flat
  /// User-edited 5-band gains (used whenever preset is `.custom`).
  var customGains: [Double] = EqualizerPreset.flat.gains
  /// Per-player preset bindings keyed by `MediaSource.ID.rawValue` (`String`, since
  /// `MediaSource.ID` is not `Codable`).
  var playerPresets: [String: EqualizerPreset] = [:]
  /// Automatically bypass and tear down the EQ tap while a voice/video call is active.
  var autoBypassCalls = true

  func gains(for preset: EqualizerPreset) -> [Double] {
    if preset == .custom {
      return EqualizerBand.sanitizeGains(customGains)
    }
    return preset.gains
  }
}
