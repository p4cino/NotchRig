import Foundation
import NotchCore

extension DisplayMetrics {
  /// 14-inch MacBook Pro at its default resolution.
  public static let macBook = Self(
    id: 1,
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    safeAreaTop: 32,
    auxiliaryLeftWidth: 663,
    auxiliaryRightWidth: 664,
    menuBarHeight: 33,
    isBuiltIn: true
  )
  /// Placed left of and above the MacBook, so its origin is negative.
  public static let external = Self(
    id: 2,
    frame: CGRect(x: -2560, y: 200, width: 2560, height: 1440),
    menuBarHeight: 30
  )
}
