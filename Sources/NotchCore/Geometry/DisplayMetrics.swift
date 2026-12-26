import Foundation

/// The facts about one display that notch layout depends on, in AppKit's global coordinates
/// (origin at the bottom left of the primary display).
public struct DisplayMetrics: Identifiable, Hashable, Sendable {
  /// `CGDirectDisplayID`.
  public let id: UInt32
  /// Persistent display UUID, falling back to `String(id)` when unavailable.
  public let stableID: String
  /// Human-readable display name.
  public let name: String
  public let frame: CGRect
  /// `NSScreen.safeAreaInsets.top`: the camera housing's height, or zero without one.
  public let safeAreaTop: CGFloat
  /// Width of the unobscured area to the left of the camera housing.
  public let auxiliaryLeftWidth: CGFloat
  /// Width of the unobscured area to the right of the camera housing.
  public let auxiliaryRightWidth: CGFloat
  /// Zero while the menu bar is hidden.
  public let menuBarHeight: CGFloat
  public let isBuiltIn: Bool

  public init(
    id: UInt32,
    frame: CGRect,
    safeAreaTop: CGFloat = 0,
    auxiliaryLeftWidth: CGFloat = 0,
    auxiliaryRightWidth: CGFloat = 0,
    menuBarHeight: CGFloat = 0,
    isBuiltIn: Bool = false,
    stableID: String? = nil,
    name: String = ""
  ) {
    self.id = id
    self.stableID = stableID ?? String(id)
    self.name = name
    self.frame = frame
    self.safeAreaTop = safeAreaTop
    self.auxiliaryLeftWidth = auxiliaryLeftWidth
    self.auxiliaryRightWidth = auxiliaryRightWidth
    self.menuBarHeight = menuBarHeight
    self.isBuiltIn = isBuiltIn
  }

  /// The camera housing, or `nil` on a display without a notch.
  public var cameraHousing: CGRect? {
    guard
      safeAreaTop > 0, safeAreaTop <= frame.height,
      auxiliaryLeftWidth > 0, auxiliaryRightWidth > 0
    else { return nil }
    let width = frame.width - auxiliaryLeftWidth - auxiliaryRightWidth
    guard width > 0 else { return nil }
    return CGRect(
      x: frame.minX + auxiliaryLeftWidth,
      y: frame.maxY - safeAreaTop,
      width: width,
      height: safeAreaTop
    )
  }
}
