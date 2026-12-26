import Foundation

/// Tells on which sides a horizontal row has content beyond its visible part.
struct ScrollOverflow: Hashable, Sendable {
  /// Hides rounding errors and the last point of a scroll.
  private static let tolerance: CGFloat = 1

  var leading = false
  var trailing = false

  init() {}

  init(offset: CGFloat, contentWidth: CGFloat, visibleWidth: CGFloat) {
    guard contentWidth - visibleWidth > Self.tolerance else { return }
    leading = offset > Self.tolerance
    trailing = contentWidth - visibleWidth - offset > Self.tolerance
  }
}
