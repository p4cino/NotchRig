import Foundation

/// One process that is capturing audio input, as far as public CoreAudio tells.
struct MeetingInputClient: Equatable, Sendable {
  var processID: Int32
  var bundleID: String?
  /// What the user knows the app as, when the system can name it.
  var displayName: String?
}

/// What the source reads in one pass, before it is interpreted. Plain facts, no decisions.
struct MeetingRawSignals: Equatable, Sendable {
  /// Whether any input-only device (a microphone, not a headset that also plays) reports that some
  /// process is running it. Devices that also play are left to `inputClients`.
  var inputDeviceRunning = false
  /// Processes that run audio input right now. Empty when none, or when the system gave no list.
  var inputClients: [MeetingInputClient] = []
  /// Whether any camera reports that another application is using it.
  var cameraInUse = false
}

/// What the plugin acts on: is something using the microphone or the camera, and which app.
struct MeetingSignalSnapshot: Equatable, Sendable {
  var isMicrophoneInUse = false
  var isCameraInUse = false
  /// The app that holds the microphone, when public API can tell. `nil` shows a generic label.
  var appName: String?

  static let idle = Self()

  var isActive: Bool { isMicrophoneInUse || isCameraInUse }

  /// Decides from the raw facts. `ownProcessID` is Notch Hub itself: its own dictation, voice
  /// capture or mic test is not a meeting, so it never counts and is never named.
  static func interpret(_ raw: MeetingRawSignals, ownProcessID: Int32) -> Self {
    let others = raw.inputClients.filter { $0.processID != ownProcessID }
    let ownRunsInput = raw.inputClients.contains { $0.processID == ownProcessID }

    let isMicrophoneInUse: Bool
    if !others.isEmpty {
      isMicrophoneInUse = true
    } else if ownRunsInput {
      // The device runs because of us, and nothing else is known to share it.
      isMicrophoneInUse = false
    } else {
      isMicrophoneInUse = raw.inputDeviceRunning
    }

    // Sorted so that two apps sharing the microphone always give the same name.
    let name =
      others
      .compactMap { $0.displayName.map(MeetingAppName.cleaned) }
      .filter { !$0.isEmpty }
      .min()
    return Self(
      isMicrophoneInUse: isMicrophoneInUse,
      isCameraInUse: raw.cameraInUse,
      appName: isMicrophoneInUse ? name : nil
    )
  }
}

/// Browsers and conferencing apps capture through helper processes, which the system names
/// "Google Chrome Helper (Renderer)". The user knows the app, not the helper.
enum MeetingAppName {
  static func cleaned(_ name: String) -> String {
    var result = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if result.hasSuffix(")"), let open = result.lastIndex(of: "(") {
      result = String(result[..<open]).trimmingCharacters(in: .whitespaces)
    }
    if result.hasSuffix(" Helper") {
      result = String(result.dropLast(" Helper".count)).trimmingCharacters(in: .whitespaces)
    }
    return result
  }
}

/// Why the source calls back.
enum MeetingSignalEvent: Equatable, Sendable {
  /// A microphone, a camera or an audio process changed. Read again.
  case hardwareChanged
  /// The Mac is about to sleep. Nothing can be known about a call until it wakes, so it ends here.
  case systemWillSleep
  /// The Mac woke up. Read again: a call may be running.
  case systemDidWake
}

/// A subscription to changes of the signals. `cancel()` is synchronous and idempotent, and no
/// callback runs after it returns.
@MainActor
protocol MeetingSignalObservation: AnyObject {
  func cancel()
}

/// Reads whether the microphone or the camera is in use, and says when that may have changed.
///
/// An implementation uses only properties that need no permission, never opens a stream and never
/// reads content.
@MainActor
protocol MeetingSignalSource: AnyObject {
  /// The current state of the hardware.
  var snapshot: MeetingSignalSnapshot { get }

  /// Calls `onChange` on the main actor whenever `snapshot` may have changed. Nothing polls.
  func observe(_ onChange: @escaping @MainActor (MeetingSignalEvent) -> Void)
    -> any MeetingSignalObservation
}
