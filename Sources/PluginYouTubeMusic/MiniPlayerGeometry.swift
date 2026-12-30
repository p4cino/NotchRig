#if canImport(CoreGraphics)
  import CoreGraphics
#else
  import Foundation  // CGFloat and CGPoint live in Foundation on Linux.
#endif

/// Plain-Swift rectangle used so mini-player placement logic compiles and tests without AppKit.
public struct MiniPlayerRect: Equatable, Sendable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public var minX: Double { x }
  public var maxX: Double { x + width }
  public var minY: Double { y }
  public var maxY: Double { y + height }
  public var midX: Double { x + width / 2 }
  public var midY: Double { y + height / 2 }

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public init(_ rect: CGRect) {
    self.init(
      x: Double(rect.origin.x),
      y: Double(rect.origin.y),
      width: Double(rect.size.width),
      height: Double(rect.size.height)
    )
  }

  public var cgRect: CGRect {
    CGRect(x: x, y: y, width: width, height: height)
  }
}

/// Screen bounds in macOS bottom-left coordinate space.
public struct MiniPlayerScreen: Equatable, Sendable {
  public let frame: MiniPlayerRect
  public let visibleFrame: MiniPlayerRect

  public init(frame: MiniPlayerRect, visibleFrame: MiniPlayerRect) {
    self.frame = frame
    self.visibleFrame = visibleFrame
  }
}

/// Computes floating mini-player frames clamped inside the screen's visible frame.
public enum MiniPlayerGeometry {
  public static let defaultWidth: Double = 288
  public static let defaultHeight: Double = 68
  public static let defaultMargin: Double = 14

  public static func frame(
    for edge: MiniPlayerEdge,
    on screen: MiniPlayerScreen,
    width: Double = defaultWidth,
    height: Double = defaultHeight,
    margin: Double = defaultMargin
  ) -> MiniPlayerRect {
    let safeWidth = max(1, min(width, screen.visibleFrame.width))
    let safeHeight = max(1, min(height, screen.visibleFrame.height))
    let visible = screen.visibleFrame

    var originX: Double
    var originY: Double

    switch edge {
    case .dock:
      let leftInset = max(0, visible.minX - screen.frame.minX)
      let rightInset = max(0, screen.frame.maxX - visible.maxX)
      let bottomInset = max(0, visible.minY - screen.frame.minY)
      if leftInset >= rightInset, leftInset > bottomInset, leftInset > 0 {
        // Dock is on the left edge.
        originX = visible.minX + margin
        originY = visible.midY - safeHeight / 2
      } else if rightInset > leftInset, rightInset > bottomInset, rightInset > 0 {
        // Dock is on the right edge.
        originX = visible.maxX - safeWidth - margin
        originY = visible.midY - safeHeight / 2
      } else {
        // Dock is at the bottom (or auto-hidden); center neatly above the Dock area.
        originX = visible.midX - safeWidth / 2
        originY = visible.minY + margin
      }
    case .bottomLeft:
      originX = visible.minX + margin
      originY = visible.minY + margin
    case .bottomRight:
      originX = visible.maxX - safeWidth - margin
      originY = visible.minY + margin
    case .topLeft:
      originX = visible.minX + margin
      originY = visible.maxY - safeHeight - margin
    case .topRight:
      originX = visible.maxX - safeWidth - margin
      originY = visible.maxY - safeHeight - margin
    }

    let maxX = max(visible.minX, visible.maxX - safeWidth)
    let maxY = max(visible.minY, visible.maxY - safeHeight)
    return MiniPlayerRect(
      x: min(max(originX, visible.minX), maxX),
      y: min(max(originY, visible.minY), maxY),
      width: safeWidth,
      height: safeHeight
    )
  }
}
