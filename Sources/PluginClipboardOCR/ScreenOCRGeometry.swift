import Foundation

/// A point in points. Plain values keep the selection maths free of AppKit and compilable on Linux.
struct ScreenOCRPoint: Equatable, Sendable {
  var x: Double
  var y: Double
}

/// A rectangle in points.
struct ScreenOCRRect: Equatable, Sendable {
  var x: Double
  var y: Double
  var width: Double
  var height: Double

  var maxX: Double { x + width }
  var maxY: Double { y + height }
}

/// One display as the selection overlay sees it.
struct ScreenOCRDisplay: Equatable, Sendable {
  /// `CGDirectDisplayID`, also `SCDisplay.displayID`.
  let id: UInt32
  /// Size in points. The overlay's view is flipped, so its origin is the top-left corner of the
  /// display, which is also the origin ScreenCaptureKit expects for `sourceRect`.
  let width: Double
  let height: Double
  /// Backing scale factor: 2 on Retina, 1 otherwise.
  let scale: Double
}

/// The region the user dragged, expressed the way the capture needs it.
struct ScreenOCRSelection: Equatable, Sendable {
  /// Display the drag happened on.
  let displayID: UInt32
  /// Region in points, relative to the top-left corner of that display.
  let sourceRect: ScreenOCRRect
  /// Backing scale of that display.
  let scale: Double
  /// Output size in pixels: `sourceRect` times `scale`, so a Retina display is captured sharp.
  let pixelWidth: Int
  let pixelHeight: Int
  /// Window numbers of the overlay, which the capture must leave out of the picture.
  var excludedWindowIDs: [UInt32] = []
}

/// Why a drag did not produce a selection.
enum ScreenOCRSelectionError: Error, Equatable, Sendable {
  /// The rectangle is smaller than ``ScreenOCRGeometry/minimumSide`` in one direction.
  case tooSmall
  /// The display has no usable size or scale.
  case invalidDisplay
}

/// Pure geometry of the selection overlay: rect normalisation and display and scale mapping.
enum ScreenOCRGeometry {
  /// Smallest side of a selection in points. A click or a twitch must not start a capture.
  static let minimumSide = 8.0
  /// Largest output in pixels, per side and in total, so one drag cannot ask for a huge image.
  static let maximumSidePixels = 16_384
  static let maximumPixelCount = 64_000_000

  /// The rectangle spanned by two corners in any order, clamped to `0...width` and `0...height`.
  static func normalizedRect(
    from start: ScreenOCRPoint,
    to end: ScreenOCRPoint,
    width: Double,
    height: Double
  ) -> ScreenOCRRect {
    let minX = clamp(min(start.x, end.x), to: 0...max(width, 0))
    let maxX = clamp(max(start.x, end.x), to: 0...max(width, 0))
    let minY = clamp(min(start.y, end.y), to: 0...max(height, 0))
    let maxY = clamp(max(start.y, end.y), to: 0...max(height, 0))
    return ScreenOCRRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  /// Turns a drag between two points of `display` (top-left origin, in points) into a selection.
  static func selection(
    dragFrom start: ScreenOCRPoint,
    to end: ScreenOCRPoint,
    on display: ScreenOCRDisplay
  ) -> Result<ScreenOCRSelection, ScreenOCRSelectionError> {
    guard display.width > 0, display.height > 0, display.scale > 0, display.scale.isFinite else {
      return .failure(.invalidDisplay)
    }
    guard start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else {
      return .failure(.tooSmall)
    }
    let rect = normalizedRect(from: start, to: end, width: display.width, height: display.height)
    guard rect.width >= minimumSide, rect.height >= minimumSide else {
      return .failure(.tooSmall)
    }
    let (pixelWidth, pixelHeight) = pixelSize(of: rect, scale: display.scale)
    return .success(
      ScreenOCRSelection(
        displayID: display.id,
        sourceRect: rect,
        scale: display.scale,
        pixelWidth: pixelWidth,
        pixelHeight: pixelHeight
      ))
  }

  /// Output size in pixels for `rect` at `scale`, at least 1 and never above the safety limits.
  static func pixelSize(of rect: ScreenOCRRect, scale: Double) -> (width: Int, height: Int) {
    var width = max(1, (rect.width * scale).rounded())
    var height = max(1, (rect.height * scale).rounded())
    let sideLimit = Double(maximumSidePixels)
    let shrinkBySide = min(1, sideLimit / width, sideLimit / height)
    width *= shrinkBySide
    height *= shrinkBySide
    let shrinkByArea = min(1, (Double(maximumPixelCount) / (width * height)).squareRoot())
    width = max(1, (width * shrinkByArea).rounded(.down))
    height = max(1, (height * shrinkByArea).rounded(.down))
    return (Int(width), Int(height))
  }

  private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
    min(max(value, range.lowerBound), range.upperBound)
  }
}
