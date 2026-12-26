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
    static let expandedContent = CGSize(width: 640, height: 256)
    /// Row for Live Activities below a pill, which has no camera housing to put them beside.
    static let activityRowHeight: CGFloat = 28
    static let horizontalMargin: CGFloat = 16
    /// Room for activities on each side of the camera housing.
    static let wingWidth: CGFloat = 96
    static let pillGap: CGFloat = 3
    static let pillHeights: ClosedRange<CGFloat> = 22...32
    static let idlePillWidth: CGFloat = 120
    static let activePillWidth: CGFloat = 280
    /// Space around the notch for its shadow and for the ears that join it to the bezel.
    static let canvasMargin: CGFloat = 36
    /// Lets the pointer open the notch from just below it.
    static let activationTolerance: CGFloat = 7
    /// How far the pointer may stray from the expanded notch without closing it.
    static let retentionPadding: CGFloat = 12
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
    expandedFrame(hasActivities: false)
  }

  /// With activities a pill grows downwards, so that its content stays where it is.
  public func expandedFrame(hasActivities: Bool) -> CGRect {
    let row = style == .pill && hasActivities ? Metrics.activityRowHeight : 0
    return topAnchoredFrame(
      width: Metrics.expandedContent.width,
      height: Metrics.expandedContent.height + obscuredHeight + row
    )
  }

  /// Frame of the transparent window that the notch is drawn in.
  ///
  /// It has room for every state, so opening and closing the notch never resizes the window.
  public var canvasFrame: CGRect {
    largestFrame(hasActivities: true)
      .insetBy(dx: -Metrics.canvasMargin, dy: -Metrics.canvasMargin)
      .intersection(display.frame)
  }

  public func hoverZones(hasActivities: Bool) -> HoverZones {
    let compact = compactFrame(hasActivities: hasActivities)
    // Reaches the top edge even where a pill floats below it: users throw the pointer up there.
    let bottom = max(display.frame.minY, compact.minY - Metrics.activationTolerance)
    let activation = CGRect(
      x: compact.minX,
      y: bottom,
      width: compact.width,
      height: max(0, display.frame.maxY - bottom)
    ).intersection(display.frame)
    let retention =
      largestFrame(hasActivities: hasActivities)
      .insetBy(dx: -Metrics.retentionPadding, dy: -Metrics.retentionPadding)
      .intersection(display.frame)
    return HoverZones(activation: activation, retention: retention.union(activation))
  }

  /// A compact notch with activities can be wider than an expanded one on a very narrow display.
  private func largestFrame(hasActivities: Bool) -> CGRect {
    expandedFrame(hasActivities: hasActivities).union(compactFrame(hasActivities: true))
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
