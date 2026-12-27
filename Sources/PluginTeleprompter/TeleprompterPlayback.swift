import Foundation

/// Playback and speed of the teleprompter as a pure value: no timer, no clock of its own.
///
/// The position is the fraction `progress` of the scrollable distance (content height minus
/// viewport height) at a moment in time, and `speed` is in points per second. Nothing ticks:
/// the position at any later moment is computed from the anchor, so a view can sample it at
/// every frame while it is on screen and the model needs only one wake-up, at the end of the
/// script. Because the position is a fraction, a change of font size or of the surface keeps
/// the reading place.
///
/// Every mutation first moves the anchor to `now` with the values that were valid until then,
/// so a change never makes the text jump.
struct TeleprompterPlayback: Equatable, Sendable {
  private(set) var speed: Double
  /// What the user asked for. It stays set while the script is held back (hovered, hidden).
  private(set) var isPlaying = false
  /// A reason to stand still that is not the user's wish: the pointer is over the script, or no
  /// surface shows it.
  private(set) var isHeld = false
  private(set) var maxOffset = 0.0

  private var anchorProgress = 0.0
  private var anchorTime = 0.0

  init(speed: Double = TeleprompterLimits.defaultSpeed) {
    self.speed = TeleprompterLimits.clampSpeed(speed)
  }

  /// Scrolls, as opposed to standing still for any reason.
  var isRunning: Bool { isPlaying && !isHeld && maxOffset > 0 && anchorProgress < 1 }

  /// How far the text has moved, from 0 to 1.
  func progress(at now: TimeInterval) -> Double {
    guard isRunning else { return anchorProgress }
    // The clock is monotonic; a smaller value only means a bug, so never run backwards.
    let elapsed = max(0, now - anchorTime)
    let reached = anchorProgress + speed * elapsed / maxOffset
    // Rounding must not leave the end a billionth away, which would need one more wake-up.
    return reached >= 1 - 1e-9 ? 1 : reached
  }

  /// Distance in points to move the text up.
  func offset(at now: TimeInterval) -> Double {
    progress(at: now) * maxOffset
  }

  /// Seconds until the end of the script, or `nil` while nothing scrolls.
  func timeUntilEnd(at now: TimeInterval) -> TimeInterval? {
    guard isRunning else { return nil }
    return max(0, (1 - progress(at: now)) * maxOffset / speed)
  }

  mutating func play(at now: TimeInterval) {
    sync(at: now)
    if anchorProgress >= 1 && maxOffset > 0 { anchorProgress = 0 }
    isPlaying = true
  }

  mutating func pause(at now: TimeInterval) {
    sync(at: now)
    isPlaying = false
  }

  mutating func toggle(at now: TimeInterval) {
    sync(at: now)
    if isPlaying { pause(at: now) } else { play(at: now) }
  }

  /// Back to the top. Keeps the user's wish to play or not.
  mutating func restart(at now: TimeInterval) {
    sync(at: now)
    anchorProgress = 0
  }

  mutating func seek(toProgress value: Double, at now: TimeInterval) {
    sync(at: now)
    anchorProgress = value.isFinite ? min(1, max(0, value)) : 0
  }

  mutating func setSpeed(_ value: Double, at now: TimeInterval) {
    sync(at: now)
    speed = TeleprompterLimits.clampSpeed(value)
  }

  mutating func setHeld(_ held: Bool, at now: TimeInterval) {
    sync(at: now)
    isHeld = held
  }

  /// Takes new measurements of the script. The position is first brought up to date with the old
  /// ones, then kept as a fraction.
  mutating func setMetrics(contentHeight: Double, viewportHeight: Double, at now: TimeInterval) {
    sync(at: now)
    let content = TeleprompterLimits.sanitizeLength(contentHeight)
    let viewport = TeleprompterLimits.sanitizeLength(viewportHeight)
    maxOffset = max(0, content - viewport)
  }

  /// Moves the anchor to `now` and, when the end was reached, ends playback there.
  mutating func sync(at now: TimeInterval) {
    let reached = progress(at: now)
    anchorProgress = reached
    anchorTime = now
    if reached >= 1 && maxOffset > 0 { isPlaying = false }
  }
}
