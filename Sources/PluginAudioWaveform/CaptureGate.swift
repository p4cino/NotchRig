/// The one rule that decides whether the process tap exists.
struct CaptureGate: Equatable, Sendable {
  /// The user pressed Connect and has not disconnected.
  var isConnected = false
  /// The waveform is on screen.
  var isVisible = false
  var isStopped = false
  /// See `playbackAllows(_:)`.
  var playbackAllows = true

  var shouldCapture: Bool { isConnected && isVisible && !isStopped && playbackAllows }

  /// True when no player is attached (playback is unknown, so the view decides) or any attached
  /// player is playing.
  static func playbackAllows(_ isPlaying: [Bool]) -> Bool {
    isPlaying.isEmpty || isPlaying.contains(true)
  }
}
