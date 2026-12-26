import Foundation

/// Computes window frames for one display.
public struct NotchGeometry: Hashable, Sendable {
  public enum Style: Hashable, Sendable {
    /// Wraps the physical camera housing and touches the top edge.
    case notch
    /// Floats just below the top edge of a display without a camera housing.
    case pill
  }

  private enum Metrics {
    static let expandedContent = CGSize(width: 560, height: 220)
    static let horizontalMargin: CGFloat = 16
    /// Room for activities on each side of the camera housing.
    static let wingWidth: CGFloat = 96
    static let pillGap: CGFloat = 3
    static let pillHeights: ClosedRange<CGFloat> = 22...32
    static let idlePillWidth: CGFloat = 120
    static let activePillWidth: CGFloat = 280
  }

  public let display: DisplayMetrics

  public init(display: DisplayMetrics) {
    self.display = display
  }

  public var style: Style {
    display.cameraHousing == nil ? .pill : .notch
  }

  /// Width in the middle of the compact window that the camera housing covers.
  public var obscuredWidth: CGFloat {
    display.cameraHousing?.width ?? 0
  }

  /// Height at the top of the window that content must avoid when expanded.
  public var obscuredHeight: CGFloat {
    display.cameraHousing?.height ?? 0
  }

  public func compactFrame(hasActivities: Bool) -> CGRect {
    if let housing = display.cameraHousing {
      guard hasActivities else { return housing }
      let wing = min(Metrics.wingWidth, display.auxiliaryLeftWidth, display.auxiliaryRightWidth)
      return housing.insetBy(dx: -wing, dy: 0)
    }
    let available = display.menuBarHeight - 2 * Metrics.pillGap
    let height = min(max(available, Metrics.pillHeights.lowerBound), Metrics.pillHeights.upperBound)
    return topAnchoredFrame(
      width: hasActivities ? Metrics.activePillWidth : Metrics.idlePillWidth,
      height: height
    )
  }

  public var expandedFrame: CGRect {
    topAnchoredFrame(
      width: Metrics.expandedContent.width,
      height: Metrics.expandedContent.height + obscuredHeight
    )
  }

  private func topAnchoredFrame(width: CGFloat, height: CGFloat) -> CGRect {
    let gap = style == .pill ? Metrics.pillGap : 0
    let center = display.cameraHousing?.midX ?? display.frame.midX
    let width = max(0, min(width, display.frame.width - 2 * Metrics.horizontalMargin))
    let height = max(0, min(height, display.frame.height - gap))
    let x = min(max((center - width / 2).rounded(), display.frame.minX), display.frame.maxX - width)
    return CGRect(
      x: x,
      y: display.frame.maxY - gap - height,
      width: width,
      height: height
    )
  }
}
