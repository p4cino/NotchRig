import Foundation

/// Turns a trackpad scroll gesture into at most one horizontal swipe.
public struct SwipeRecognizer: Sendable {
  public enum Direction: Sendable {
    case left
    case right
  }

  private static let threshold: CGFloat = 40

  private var translation = CGSize.zero
  private var hasFired = false

  public init() {}

  /// Call when the fingers touch the trackpad.
  public mutating func begin() {
    self = Self()
  }

  /// Returns a direction once the gesture has moved far enough and is clearly horizontal.
  public mutating func move(deltaX: CGFloat, deltaY: CGFloat) -> Direction? {
    translation.width += deltaX
    translation.height += deltaY
    guard
      !hasFired,
      abs(translation.width) >= Self.threshold,
      abs(translation.width) > 2 * abs(translation.height)
    else { return nil }
    hasFired = true
    return translation.width < 0 ? .left : .right
  }
}
