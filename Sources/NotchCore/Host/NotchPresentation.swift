import Foundation

/// Material drawn behind the notch content.
public enum NotchSurface: Hashable, Sendable {
  case glass
  case black
}

/// Everything the window layer needs to draw the notch, derived purely from the core state.
public struct NotchPresentation: Hashable, Sendable {
  private static let compactNotchCornerRadius: CGFloat = 10
  private static let expandedCornerRadius: CGFloat = 24

  public let frame: CGRect
  public let surface: NotchSurface
  public let cornerRadius: CGFloat
  /// `false` when the window continues the top edge of the display.
  public let roundsTopCorners: Bool
  public let acceptsKeyboard: Bool
  public let isHiddenFromScreenCapture: Bool

  public init(
    geometry: NotchGeometry,
    mode: NotchHostModel.Mode,
    hasActivities: Bool,
    settings: NotchSettings.Values
  ) {
    let isCompact = mode == .compact
    let isNotch = geometry.style == .notch

    frame = isCompact ? geometry.compactFrame(hasActivities: hasActivities) : geometry.expandedFrame
    // A compact notch is always black, since any other material would reveal the outline of the
    // camera housing.
    surface = settings.theme == .liquidGlass && !(isNotch && isCompact) ? .glass : .black
    cornerRadius =
      switch (isCompact, isNotch) {
      case (true, true): Self.compactNotchCornerRadius
      case (true, false): frame.height / 2
      case (false, _): Self.expandedCornerRadius
      }
    roundsTopCorners = !isNotch
    acceptsKeyboard = mode == .commandPalette
    isHiddenFromScreenCapture = settings.isHiddenFromScreenCapture
  }
}
