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

  /// Rough tab width for frame-0 overflow estimation before AppKit reports scroll geometry.
  static func estimatedTabWidth(shortName: String) -> CGFloat {
    34 + CGFloat(shortName.count) * 7.2
  }

  /// Estimates edge overflow on frame 0 with the selected tab centered in `visibleWidth`.
  static func estimatedTabBar(
    tabWidths: [CGFloat],
    selectedIndex: Int?,
    visibleWidth: CGFloat
  ) -> ScrollOverflow {
    guard !tabWidths.isEmpty, visibleWidth.isFinite, visibleWidth > 0 else {
      return ScrollOverflow()
    }
    let totalWidth = tabWidths.reduce(0, +)
    guard totalWidth - visibleWidth > Self.tolerance else {
      return ScrollOverflow()
    }
    let offset: CGFloat
    if let idx = selectedIndex, tabWidths.indices.contains(idx) {
      let selectedMidX = tabWidths.prefix(idx).reduce(0, +) + tabWidths[idx] * 0.5
      offset = min(max(0, selectedMidX - visibleWidth * 0.5), totalWidth - visibleWidth)
    } else {
      offset = 0
    }
    return ScrollOverflow(offset: offset, contentWidth: totalWidth, visibleWidth: visibleWidth)
  }
}
