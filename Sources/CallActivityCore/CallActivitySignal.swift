import Foundation

/// One process that is capturing audio input, as far as public CoreAudio tells.
public struct CallInputClient: Equatable, Sendable {
  public var processID: Int32
  public var bundleID: String?
  /// What the user knows the app as, when the system can name it.
  public var displayName: String?

  public init(processID: Int32, bundleID: String? = nil, displayName: String? = nil) {
    self.processID = processID
    self.bundleID = bundleID
    self.displayName = displayName
  }
}

/// What the source reads in one pass, before it is interpreted. Plain facts, no decisions.
public struct CallRawSignals: Equatable, Sendable {
  /// Whether any input-only device (a microphone, not a headset that also plays) reports that some
  /// process is running it. Devices that also play are left to `inputClients`.
  public var inputDeviceRunning: Bool
  /// Processes that run audio input right now. Empty when none, or when the system gave no list.
  public var inputClients: [CallInputClient]
  /// Whether any camera reports that another application is using it.
  public var cameraInUse: Bool

  public init(
    inputDeviceRunning: Bool = false,
    inputClients: [CallInputClient] = [],
    cameraInUse: Bool = false
  ) {
    self.inputDeviceRunning = inputDeviceRunning
    self.inputClients = inputClients
    self.cameraInUse = cameraInUse
  }
}

/// What callers act on: is something using the microphone or the camera, and which app.
public struct CallActivitySnapshot: Equatable, Sendable {
  public var isMicrophoneInUse: Bool
  public var isCameraInUse: Bool
  /// The app that holds the microphone, when public API can tell. `nil` shows a generic label.
  public var appName: String?

  public init(
    isMicrophoneInUse: Bool = false,
    isCameraInUse: Bool = false,
    appName: String? = nil
  ) {
    self.isMicrophoneInUse = isMicrophoneInUse
    self.isCameraInUse = isCameraInUse
    self.appName = appName
  }

  public static let idle = Self()

  public var isActive: Bool { isMicrophoneInUse || isCameraInUse }

  /// Decides from the raw facts. `ownProcessID` is Notch Hub itself: its own dictation, voice
  /// capture or mic test is not a call, so it never counts and is never named.
  ///
  /// When `includeCamera` is `false`, `isCameraInUse` is forced to `false` so audio-only consumers
  /// such as Equalizer ignore camera usage.
  public static func interpret(
    _ raw: CallRawSignals,
    ownProcessID: Int32,
    includeCamera: Bool = true
  ) -> Self {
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
      .compactMap { $0.displayName.map(CallAppName.cleaned) }
      .filter { !$0.isEmpty }
      .min()
    return Self(
      isMicrophoneInUse: isMicrophoneInUse,
      isCameraInUse: includeCamera && raw.cameraInUse,
      appName: isMicrophoneInUse ? name : nil
    )
  }
}

/// Browsers and conferencing apps capture through helper processes, which the system names
/// "Google Chrome Helper (Renderer)". The user knows the app, not the helper.
public enum CallAppName {
  public static func cleaned(_ name: String) -> String {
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
public enum CallActivityEvent: Equatable, Sendable {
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
public protocol CallActivityObservation: AnyObject {
  func cancel()
}

/// Reads whether the microphone or the camera is in use, and says when that may have changed.
///
/// An implementation uses only properties that need no permission, never opens a stream and never
/// reads content.
@MainActor
public protocol CallActivitySource: AnyObject {
  /// The current state of the hardware.
  var snapshot: CallActivitySnapshot { get }

  /// Calls `onChange` on the main actor whenever `snapshot` may have changed. Nothing polls.
  func observe(_ onChange: @escaping @MainActor (CallActivityEvent) -> Void)
    -> any CallActivityObservation
}
