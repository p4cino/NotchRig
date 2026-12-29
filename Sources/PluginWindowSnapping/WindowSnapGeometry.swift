import Foundation

/// Platform-independent rectangle used for pure multi-display geometry calculations and Linux tests.
public struct SnapRect: Codable, Hashable, Sendable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public var minX: Double { x }
  public var maxX: Double { x + width }
  public var minY: Double { y }
  public var maxY: Double { y + height }

  public func intersectionArea(with other: SnapRect) -> Double {
    let overlapWidth = min(maxX, other.maxX) - max(minX, other.minX)
    let overlapHeight = min(maxY, other.maxY) - max(minY, other.minY)
    guard overlapWidth > 0, overlapHeight > 0 else { return 0 }
    return overlapWidth * overlapHeight
  }
}

/// Platform-independent display metrics in AppKit bottom-left coordinate space.
public struct SnapDisplay: Hashable, Sendable {
  public let id: String
  /// Full display bounds in AppKit global coordinates (origin bottom-left).
  public let frame: SnapRect
  /// Usable area excluding menu bar and Dock, in AppKit global coordinates.
  public let visibleFrame: SnapRect
  /// True for the macOS primary display whose `frame.origin == (0, 0)`.
  public let isPrimary: Bool

  public init(id: String, frame: SnapRect, visibleFrame: SnapRect, isPrimary: Bool) {
    self.id = id
    self.frame = frame
    self.visibleFrame = visibleFrame
    self.isPrimary = isPrimary
  }
}

/// Supported window snap zones.
public enum SnapZone: String, CaseIterable, Codable, Sendable, Identifiable {
  case leftHalf
  case rightHalf
  case topHalf
  case bottomHalf
  case maximize
  case topLeftQuarter
  case topRightQuarter
  case bottomLeftQuarter
  case bottomRightQuarter
  case center

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .leftHalf: L10n.string("Left Half")
    case .rightHalf: L10n.string("Right Half")
    case .topHalf: L10n.string("Top Half")
    case .bottomHalf: L10n.string("Bottom Half")
    case .maximize: L10n.string("Maximize")
    case .topLeftQuarter: L10n.string("Top Left")
    case .topRightQuarter: L10n.string("Top Right")
    case .bottomLeftQuarter: L10n.string("Bottom Left")
    case .bottomRightQuarter: L10n.string("Bottom Right")
    case .center: L10n.string("Center")
    }
  }

  public var shortTitle: String {
    switch self {
    case .leftHalf: L10n.string("Left")
    case .rightHalf: L10n.string("Right")
    case .topHalf: L10n.string("Top")
    case .bottomHalf: L10n.string("Bottom")
    case .maximize: L10n.string("Max")
    case .topLeftQuarter: L10n.string("TL")
    case .topRightQuarter: L10n.string("TR")
    case .bottomLeftQuarter: L10n.string("BL")
    case .bottomRightQuarter: L10n.string("BR")
    case .center: L10n.string("Center")
    }
  }

  public var systemImage: String {
    switch self {
    case .leftHalf: "rectangle.lefthalf.filled"
    case .rightHalf: "rectangle.righthalf.filled"
    case .topHalf: "rectangle.tophalf.filled"
    case .bottomHalf: "rectangle.bottomhalf.filled"
    case .maximize: "rectangle.fill"
    case .topLeftQuarter: "rectangle.inset.topleft.filled"
    case .topRightQuarter: "rectangle.inset.topright.filled"
    case .bottomLeftQuarter: "rectangle.inset.bottomleft.filled"
    case .bottomRightQuarter: "rectangle.inset.bottomright.filled"
    case .center: "rectangle.center.inset.filled"
    }
  }
}

/// Pure multi-display snap geometry and AppKit bottom-left ↔ Accessibility top-left Y-flip math.
public enum WindowSnapGeometry {
  /// Returns the primary display's height used for AppKit ↔ Accessibility Y-flip conversion.
  ///
  /// On macOS, Accessibility coordinates share the origin `(0, 0)` at the **top-left of the primary
  /// display** (the display whose AppKit `frame.origin == (0, 0)`, NOT `NSScreen.main`).
  public static func primaryDisplay(in displays: [SnapDisplay]) -> SnapDisplay? {
    displays.first(where: \.isPrimary)
      ?? displays.first(where: { $0.frame.x == 0 && $0.frame.y == 0 })
      ?? displays.first
  }

  /// Converts an AppKit bottom-left rect into Accessibility top-left coordinates.
  public static func appKitToAX(_ rect: SnapRect, primaryHeight: Double) -> SnapRect {
    SnapRect(
      x: rect.x,
      y: primaryHeight - (rect.y + rect.height),
      width: rect.width,
      height: rect.height
    )
  }

  /// Converts an Accessibility top-left rect back into AppKit bottom-left coordinates.
  /// Mathematically identical to `appKitToAX` (self-inverse involution).
  public static func axToAppKit(_ rect: SnapRect, primaryHeight: Double) -> SnapRect {
    appKitToAX(rect, primaryHeight: primaryHeight)
  }

  /// Selects the display whose `frame` has the largest overlap area with `windowAppKitFrame`,
  /// falling back to the primary display when there is zero intersection.
  public static func targetDisplay(
    forWindowAppKitFrame windowFrame: SnapRect,
    in displays: [SnapDisplay]
  ) -> SnapDisplay? {
    guard !displays.isEmpty else { return nil }
    var bestDisplay: SnapDisplay?
    var bestArea: Double = 0
    for display in displays {
      let area = display.frame.intersectionArea(with: windowFrame)
      if area > bestArea {
        bestArea = area
        bestDisplay = display
      }
    }
    return bestDisplay ?? primaryDisplay(in: displays)
  }

  /// Computes the target rect for `zone` inside `visibleFrame` (AppKit bottom-left coordinates).
  /// Odd widths/heights are partitioned using `floor` + exact remainder so adjacent halves and
  /// quarters meet with zero gap and stay strictly inside `visibleFrame`.
  public static func targetAppKitRect(for zone: SnapZone, in visibleFrame: SnapRect) -> SnapRect {
    let x0 = visibleFrame.x
    let y0 = visibleFrame.y
    let w = max(0, visibleFrame.width)
    let h = max(0, visibleFrame.height)

    let leftW = floor(w / 2.0)
    let rightW = w - leftW
    let bottomH = floor(h / 2.0)
    let topH = h - bottomH

    switch zone {
    case .maximize:
      return SnapRect(x: x0, y: y0, width: w, height: h)
    case .leftHalf:
      return SnapRect(x: x0, y: y0, width: leftW, height: h)
    case .rightHalf:
      return SnapRect(x: x0 + leftW, y: y0, width: rightW, height: h)
    case .topHalf:
      return SnapRect(x: x0, y: y0 + bottomH, width: w, height: topH)
    case .bottomHalf:
      return SnapRect(x: x0, y: y0, width: w, height: bottomH)
    case .topLeftQuarter:
      return SnapRect(x: x0, y: y0 + bottomH, width: leftW, height: topH)
    case .topRightQuarter:
      return SnapRect(x: x0 + leftW, y: y0 + bottomH, width: rightW, height: topH)
    case .bottomLeftQuarter:
      return SnapRect(x: x0, y: y0, width: leftW, height: bottomH)
    case .bottomRightQuarter:
      return SnapRect(x: x0 + leftW, y: y0, width: rightW, height: bottomH)
    case .center:
      let centerW = min(w, floor(w * 0.7))
      let centerH = min(h, floor(h * 0.75))
      let centerX = x0 + floor((w - centerW) / 2.0)
      let centerY = y0 + floor((h - centerH) / 2.0)
      return SnapRect(x: centerX, y: centerY, width: centerW, height: centerH)
    }
  }

  /// End-to-end calculation: takes the focused window's AX frame and all displays (in AppKit
  /// coordinates), chooses the display, snaps inside its `visibleFrame`, and returns the target
  /// frame in Accessibility top-left coordinates.
  public static func snapTargetAXRect(
    for zone: SnapZone,
    windowAXFrame: SnapRect,
    displays: [SnapDisplay]
  ) -> SnapRect? {
    guard let primary = primaryDisplay(in: displays) else { return nil }
    let primaryHeight = primary.frame.height
    let windowAppKit = axToAppKit(windowAXFrame, primaryHeight: primaryHeight)
    guard let display = targetDisplay(forWindowAppKitFrame: windowAppKit, in: displays) else {
      return nil
    }
    let snappedAppKit = targetAppKitRect(for: zone, in: display.visibleFrame)
    return appKitToAX(snappedAppKit, primaryHeight: primaryHeight)
  }

  /// Maps a top-edge drag release point (AppKit global coordinates) to a snap zone, returning
  /// `nil` if the point is not at an exposed top edge (for example, shared with a screen stacked
  /// directly above it).
  public static func dragToTopZone(
    pointX: Double,
    pointY: Double,
    in displays: [SnapDisplay],
    topThreshold: Double = 14.0
  ) -> SnapZone? {
    guard
      let display = displays.first(where: {
        pointX >= $0.frame.minX && pointX <= $0.frame.maxX
          && pointY >= $0.frame.minY && pointY <= $0.frame.maxY
      })
    else { return nil }

    let distanceFromTop = display.frame.maxY - pointY
    guard distanceFromTop >= 0, distanceFromTop <= topThreshold else { return nil }

    // Ignore edges shared with another display stacked above this one so moving a window between
    // vertical monitors never triggers an accidental maximize.
    let hasDisplayAbove = displays.contains { other in
      guard other.id != display.id else { return false }
      let horizontalOverlap = min(other.frame.maxX, pointX + 1) > max(other.frame.minX, pointX - 1)
      let stackedAbove = abs(other.frame.minY - display.frame.maxY) <= 4.0
      return horizontalOverlap && stackedAbove
    }
    guard !hasDisplayAbove else { return nil }

    let fraction = (pointX - display.frame.minX) / max(1, display.frame.width)
    if fraction < 0.25 {
      return .leftHalf
    } else if fraction > 0.75 {
      return .rightHalf
    } else {
      return .maximize
    }
  }
}
